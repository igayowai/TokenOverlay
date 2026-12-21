import Foundation

// The CPU lines over the meters (Windows CpuTop.cs; docs/port-spec/ui.md §4.3): the two program groups that used the
// most processor time over the last readings, who started their work (Claude, GPT, OpenCode, …) and the Claude Code
// session or Codex thread behind it. A group is a program with all it started, up to a program a system root started;
// a process under a session's `claude` belongs to that session, which its command line names (`--resume <id>`).
// Work whose parents no longer lead to a session (macOS hands an orphan to launchd) is named by the session id in its
// head's environment (CLAUDE_CODE_SESSION_ID, the user's choice on 2026-11-10); work Codex started by its thread
// (CODEX_THREAD_ID, 2026-11-15). Only the user's own processes, and only that one variable is looked for.
// Mac differences: no ".exe"; a group whose head lives in an app bundle is keyed and named by the bundle (an app's
// launchd-started pieces and its helpers are one group, "Google Chrome", not "Google Chrome Helper (Renderer)").
public enum CpuTop {
    public static let every: TimeInterval = 2
    public static let unknownSession = "이름 모름"
    /// In place of a session's name when the app itself is the busy one (the user's choice, 2026-11-15).
    public static let appItself = "앱"
    /// Up to four busy lines above the meters (filtered strictly to > 3% share).
    public static let rowCount = 4
    /// Minimum rounded CPU share (%) for a group to be displayed (> 3% means >= 4%).
    public static let minDisplayedPercent = 4
    /// Shown until the second reading.
    public static let measuring = "CPU 재는 중…"

    /// A process as one reading saw it. `path`: its program file ("" or a bare name when unknown). `used`: processor
    /// time over the window (any unit, the same as the capacity), -1 when not known. `session`: nil for a process that
    /// is not a Claude Code session, "" for one without an id, else its id. `paseoAgent`: nil outside a Paseo agent,
    /// "" when spawned under Paseo without a readable `PASEO_AGENT_ID`, else its id. `created`: start time (0 unknown).
    public struct Proc: Equatable, Sendable {
        public var pid: Int32, parent: Int32, path: String, created: Int64, used: Int64, session: String?, paseoAgent: String?

        public init(pid: Int32, parent: Int32, path: String, created: Int64 = 10, used: Int64, session: String? = nil,
                    paseoAgent: String? = nil) {
            self.pid = pid; self.parent = parent; self.path = path; self.created = created; self.used = used
            self.session = session; self.paseoAgent = paseoAgent
        }

        /// The program's file name (normalizing native Claude Code versioned binaries to `"claude"`).
        public var exe: String { CpuTop.executableName(for: path) }
        /// The outermost app bundle the program lives in (`/Applications/Claude.app`), if any.
        public var appPath: String? { CpuTop.appPath(path) }
        /// That bundle's name without ".app".
        public var app: String? {
            guard let bundle = appPath else { return nil }
            let utf8 = bundle.utf8
            // `appPath` always ends in ".app" (4 ASCII bytes).
            guard utf8.count >= 4 else { return nil }
            let end = utf8.index(utf8.endIndex, offsetBy: -4)
            var start = end
            while start > utf8.startIndex {
                let prev = utf8.index(before: start)
                if utf8[prev] == 0x2F { break }
                start = prev
            }
            return start == end ? ".app" : String(bundle[start..<end])
        }
        /// The name the line shows: the app's, else the program's.
        public var name: String { app ?? exe }
    }

    @inline(__always)
    private static func asciiLowerByte(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
    }

    /// Fast ASCII-only lowercasing (leaves non-ASCII UTF-8 bytes intact; zero allocations when already lowercase).
    static func asciiLowercased(_ text: String) -> String {
        let utf8 = text.utf8
        var needsLower = false
        for b in utf8 where b >= 65 && b <= 90 {
            needsLower = true
            break
        }
        guard needsLower else { return text }
        var out: [UInt8] = []
        out.reserveCapacity(utf8.count)
        for b in utf8 { out.append(asciiLowerByte(b)) }
        return String(decoding: out, as: UTF8.self)
    }

    /// kernel_task and launchd: never counted, never a parent (Windows pid 0 and 4).
    static func isSystem(_ pid: Int32) -> Bool { pid <= 1 }

    /// Started by the system or the login: a group stops under these (Windows explorer, services, svchost, …).
    static let roots: Set<String> = ["launchd", "loginwindow", "login", "windowserver", "kernel_task"]
    static func isRoot(_ p: Proc) -> Bool { isSystem(p.pid) || roots.contains(asciiLowercased(p.exe)) }

    /// Who started the work (2026-11-15: "누가 시전한건지도 로고로"): the nearest of these among the busiest process and
    /// its parents, drawn by its app's icon (`bundleID`), by its word when the app is not installed. `programs`: its
    /// program file names (and any starting with `prefix`); `apps`: its app bundles (all their helpers count).
    public struct Launcher: Equatable, Sendable {
        public let word: String, programs: [String], prefix: String?, apps: [String], bundleID: String?
        private let programsLower: [String]
        private let prefixLower: String?
        private let appsLower: [String]

        public init(word: String, programs: [String], prefix: String?, apps: [String], bundleID: String?) {
            self.word = word
            self.programs = programs
            self.prefix = prefix
            self.apps = apps
            self.bundleID = bundleID
            self.programsLower = programs.map(CpuTop.asciiLowercased)
            self.prefixLower = prefix.map(CpuTop.asciiLowercased)
            self.appsLower = apps.map(CpuTop.asciiLowercased)
        }

        func matchesLower(exeLower: String, appLower: String?) -> Bool {
            if programsLower.contains(exeLower) { return true }
            if let prefixLower, exeLower.hasPrefix(prefixLower) { return true }
            if let appLower, appsLower.contains(appLower) { return true }
            return false
        }

        public func matches(_ p: Proc) -> Bool {
            let exeLower = CpuTop.asciiLowercased(p.exe)
            let appLower = p.app.map(CpuTop.asciiLowercased)
            return matchesLower(exeLower: exeLower, appLower: appLower)
        }
    }

    /// Paseo desktop app (`Paseo.app` and its Supervisor/Daemon/Helper processes) and CLI.
    public static let paseoLauncher = Launcher(word: "Paseo", programs: ["Paseo", "paseo"], prefix: nil, apps: ["Paseo"],
                                               bundleID: HostApp.paseo.bundleID)

    public static let launchers: [Launcher] = [
        // Claude.app and its helpers; Claude Code's own `claude` (the app's copy sits in a `claude.app` of its own).
        Launcher(word: "Claude", programs: ["claude"], prefix: nil, apps: ["Claude"], bundleID: HostApp.claude.bundleID),
        // ChatGPT.app holds Codex on a Mac (CodexCLI.app inside it); the `codex` CLI and its `codex-*` helpers.
        Launcher(word: "GPT", programs: ["ChatGPT", "codex"], prefix: "codex-", apps: ["ChatGPT", "Codex", "CodexCLI"],
                 bundleID: HostApp.codex.bundleID),
        Launcher(word: "OpenCode", programs: ["opencode"], prefix: "opencode-", apps: ["OpenCode"], bundleID: HostApp.openCode.bundleID),
        Launcher(word: "DeepSeek", programs: ["DeepSeek Harness"], prefix: nil, apps: ["DeepSeek Harness"],
                 bundleID: HostApp.deepSeekHarness.bundleID),
        Launcher(word: "Antigravity", programs: ["Antigravity", "agy"], prefix: nil, apps: ["Antigravity"],
                 bundleID: HostApp.antigravity.bundleID),
        Launcher(word: "Gemini", programs: ["Gemini"], prefix: nil, apps: ["Gemini"], bundleID: nil),
        paseoLauncher,
    ]

    public static func launcherOf(_ p: Proc) -> Launcher? {
        let exeLower = asciiLowercased(p.exe)
        let appLower = p.app.map(asciiLowercased)
        for launcher in launchers where launcher.matchesLower(exeLower: exeLower, appLower: appLower) {
            return launcher
        }
        return nil
    }
    public static func launcherOf(exe: String) -> Launcher? { launcherOf(Proc(pid: 2, parent: 0, path: exe, used: 0)) }
    /// The launcher whose word starts the program part of a line, if one does.
    public static func launcherWord(_ word: String) -> Launcher? { launchers.first { $0.word == word } }
    /// True when `word` is a leading CPU share token (`"0%"`…`"100%"`, etc.).
    public static func isShareWord(_ word: String) -> Bool {
        guard word.count >= 2, word.last == "%" else { return false }
        return word.dropLast().allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    /// Maps a Paseo agent's provider name (`"antigravity"`, `"claude"`, `"codex"`, `"opencode"`, …) to its launcher.
    public static func launcherFor(paseoProvider: String) -> Launcher? {
        switch paseoProvider.lowercased() {
        case "claude": return launchers[0]
        case "codex": return launchers[1]
        case "opencode": return launchers[2]
        case "deepseek", "deepseek-harness": return launchers[3]
        case "antigravity": return launchers[4]
        case "gemini": return launchers[5]
        default: return nil
        }
    }

    /// Summary of a Paseo agent for the CPU lines: its display title and provider.
    public struct PaseoAgentInfo: Equatable, Sendable {
        public var title: String?
        public var provider: String?
        public init(title: String? = nil, provider: String? = nil) { self.title = title; self.provider = provider }
    }

    public enum ProgramIcon: Equatable, Sendable {
        case app(String)
        case builtIn(Mark)

        public enum Mark: Hashable, Sendable {
            case python, node, bun, deno, rust, swift, go, java, kotlin, ruby, php, dotnet, lua, perl, julia, r
            case clang, git, docker, ffmpeg, ripgrep, spotlight
        }

        static func forProgram(_ process: Proc) -> Self? {
            if let path = process.appPath { return .app(path) }
            return CpuTop.runtimeMark(process.exe).map(Self.builtIn)
        }
    }

    /// Keep standalone names in diagnostic text. Only named rows keep their title after drawing the program icon.
    public struct TopRow: Equatable, Sendable {
        public var text: String, host: String?, launcher: String?, sessionBadge: Bool
        public var programIcon: ProgramIcon?
        public var named: Bool

        public init(_ text: String, host: String? = nil, launcher: String? = nil,
                    programIcon: ProgramIcon? = nil, named: Bool = false, sessionBadge: Bool = false) {
            self.text = text; self.host = host; self.launcher = launcher; self.sessionBadge = sessionBadge
            self.programIcon = programIcon; self.named = named
        }
    }

    /// One line of a reading: its text, the busiest process of its group, its outer host (when Paseo ran an agent),
    /// who started it, whether the name is a Claude session's while another app started the work, and whether the line
    /// leads with a session/sub-agent/thread name (so the drawer never mistakes the title for a runtime logo).
    public struct Ranked: Equatable, Sendable {
        public var text: String, heaviest: Int32, host: Launcher?, launcher: Launcher?, claudeName: Bool, named: Bool = false
        public var programIcon: ProgramIcon?

        var topRow: TopRow {
            TopRow(text, host: host?.bundleID, launcher: launcher?.bundleID,
                   programIcon: programIcon, named: named, sessionBadge: claudeName)
        }
    }

    /// Rounded CPU share (0...100) of `used` against `capacity` using round-to-nearest-even.
    public static func roundedPercent(used: Int64, capacity: Int64) -> Int {
        guard capacity > 0, used > 0 else { return 0 }
        let rawPercent = Int((100 * Double(used) / Double(capacity)).rounded(.toNearestOrEven))
        return min(100, max(0, rawPercent))
    }

    /// Formats one ranked group into a display line, reusing identical host/launcher/session/thread rules
    /// for both stateless `CpuTop.lines` and `CpuTopSampler`'s group-level rolling window.
    public static func formatRanked(percent: Int, heaviest: Proc, session: String?, paseoAgent: String?,
                                    rawLauncher: Launcher?, titleOf: (String) -> String?,
                                    codexThread: () -> String? = { nil },
                                    paseoAgentOf: ((String) -> PaseoAgentInfo?)? = nil) -> Ranked {
        let share = "\(percent)%"
        let paseoInfo = paseoAgent.flatMap { $0.isEmpty ? nil : paseoAgentOf?($0) }
        let isPaseoAgent = paseoAgent != nil
        let host: Launcher?
        let launcher: Launcher?
        if isPaseoAgent {
            let agentLauncher: Launcher?
            if let raw = rawLauncher, raw != paseoLauncher {
                agentLauncher = raw
            } else if let provider = paseoInfo?.provider, let mapped = launcherFor(paseoProvider: provider) {
                agentLauncher = mapped
            } else if session != nil {
                agentLauncher = launchers[0]
            } else {
                agentLauncher = nil
            }
            if let agentLauncher {
                host = paseoLauncher
                launcher = agentLauncher
            } else {
                host = nil
                launcher = paseoLauncher
            }
        } else {
            host = nil
            // A session's work whose parents no longer lead to an app (its environment named the session) is Claude's.
            launcher = rawLauncher ?? (session == nil ? nil : launchers[0])
        }
        let own = launcher?.matches(heaviest) == true
        let launcherPrefix = [host?.word, launcher?.word].compactMap { $0 }.joined(separator: " ")
        let programIcon = own ? nil : ProgramIcon.forProgram(heaviest)
        func namedLine(_ sessionName: String) -> String {
            let head = launcherPrefix.isEmpty ? "\(share) \(sessionName)" : "\(share) \(launcherPrefix) \(sessionName)"
            return own || programIcon != nil ? head : "\(head) · \(heaviest.name)"
        }
        let text: String
        var claudeName = false
        var named = false
        if isPaseoAgent {
            let id = paseoAgent!
            let paseoTitle = paseoInfo?.title.flatMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            var claudeFallback = false
            let fallbackTitle: String? = {
                if let session, !session.isEmpty, let raw = titleOf(session) {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        claudeFallback = true
                        return trimmed
                    }
                }
                if launcher == launchers[1], let raw = codexThread() {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
                return nil
            }()
            if let sessionName = paseoTitle ?? fallbackTitle ?? (id.isEmpty ? nil : String(id.prefix(8))) {
                text = namedLine(sessionName)
                named = true
                claudeName = paseoTitle == nil && claudeFallback && launcher != nil && launcher != launchers[0]
            } else if launcher != nil, own {
                text = "\(share) \(launcherPrefix) · \(appItself)"
            } else {
                text = launcherPrefix.isEmpty ? "\(share) \(heaviest.name)" : "\(share) \(launcherPrefix) \(heaviest.name)"
            }
        } else if session == nil, launcher != nil, own {
            text = "\(share) \(launcherPrefix) · \(appItself)"
        } else if session == nil {
            if launcher == launchers[1], let rawThread = codexThread() {
                let thread = rawThread.trimmingCharacters(in: .whitespacesAndNewlines)
                if !thread.isEmpty {
                    text = namedLine(thread)
                    named = true
                } else {
                    text = launcherPrefix.isEmpty ? "\(share) \(heaviest.name)" : "\(share) \(launcherPrefix) \(heaviest.name)"
                }
            } else {
                text = launcherPrefix.isEmpty ? "\(share) \(heaviest.name)" : "\(share) \(launcherPrefix) \(heaviest.name)"
            }
        } else {
            let id = session!
            let sessionName = id.isEmpty ? unknownSession : titleOf(id) ?? String(id.prefix(8))
            text = namedLine(sessionName)
            named = true
            claudeName = launcher != nil && launcher != launchers[0]
        }
        return Ranked(text: text, heaviest: heaviest.pid, host: host, launcher: launcher, claudeName: claudeName,
                      named: named, programIcon: programIcon)
    }

    /// The busiest group's line, or nil when nothing meets `minPercent`.
    public static func line(_ procs: [Proc], capacity: Int64, titleOf: (String) -> String?,
                            minPercent: Int = minDisplayedPercent,
                            codexThreadOf: ((Proc) -> String?)? = nil,
                            paseoAgentOf: ((String) -> PaseoAgentInfo?)? = nil) -> String? {
        lines(procs, capacity: capacity, titleOf: titleOf, count: 1, minPercent: minPercent,
              codexThreadOf: codexThreadOf, paseoAgentOf: paseoAgentOf).first?.text
    }

    /// The lines of the busiest groups, the busiest first, at most `count`, filtered to rounded share >= `minPercent`.
    /// `codexThreadOf`: for work GPT started and no Claude session, the name of the Codex thread behind the process,
    /// or nil. `paseoAgentOf`: title and provider of a Paseo agent by its `PASEO_AGENT_ID`.
    public static func lines(_ procs: [Proc], capacity: Int64, titleOf: (String) -> String?, count: Int = rowCount,
                             minPercent: Int = minDisplayedPercent,
                             codexThreadOf: ((Proc) -> String?)? = nil,
                             paseoAgentOf: ((String) -> PaseoAgentInfo?)? = nil) -> [Ranked] {
        guard capacity > 0, count > 0 else { return [] }
        let byPid = index(procs)
        struct Group { var used: Int64; var session: String?; var paseoAgent: String?; var heaviest: Proc }
        var order: [String] = []
        var groups: [String: Group] = [:]
        for p in procs where p.used > 0 && !isSystem(p.pid) {
            let (key, _, session, paseoAgent) = groupOf(p, byPid)
            if var g = groups[key] {
                g.used += p.used
                if g.session == nil, let session { g.session = session }
                if g.paseoAgent == nil || g.paseoAgent == "", let paseoAgent, !paseoAgent.isEmpty { g.paseoAgent = paseoAgent }
                if p.used > g.heaviest.used { g.heaviest = p }
                groups[key] = g
            } else {
                order.append(key)
                groups[key] = Group(used: p.used, session: session, paseoAgent: paseoAgent, heaviest: p)
            }
        }
        // Filter by minPercent BEFORE taking prefix(count); busiest first, equal ones in the order met.
        let ranked = order.enumerated().compactMap { (offset, key) -> (offset: Int, group: Group, percent: Int)? in
            let g = groups[key]!
            let clampedPercent = roundedPercent(used: g.used, capacity: capacity)
            guard clampedPercent >= minPercent else { return nil }
            return (offset, g, clampedPercent)
        }.sorted { a, b in
            a.group.used != b.group.used ? a.group.used > b.group.used : a.offset < b.offset
        }.prefix(count)
        return ranked.map { item in
            let top = item.group
            return formatRanked(percent: item.percent, heaviest: top.heaviest, session: top.session,
                                paseoAgent: top.paseoAgent, rawLauncher: startedBy(top.heaviest, byPid),
                                titleOf: titleOf, codexThread: { codexThreadOf?(top.heaviest) },
                                paseoAgentOf: paseoAgentOf)
        }
    }

    static func index(_ procs: [Proc]) -> [Int32: Proc] {
        var byPid: [Int32: Proc] = [:]
        for p in procs { byPid[p.pid] = p }
        return byPid
    }

    /// Where a group stops: a parent gone, a system root, or a pid reused by a later process.
    private static func heads(_ node: Proc, _ byPid: [Int32: Proc]) -> Proc? {
        guard let parent = byPid[node.parent], !isRoot(parent), node.parent != node.pid,
              !(parent.created > node.created && node.created > 0) else { return nil }
        return parent
    }

    /// The nearest launcher among the process and its parents, stopping where its group does.
    static func startedBy(_ p: Proc, _ byPid: [Int32: Proc]) -> Launcher? {
        var node = p
        for _ in 0..<64 {
            if let found = launcherOf(node) { return found }
            guard let parent = heads(node, byPid) else { return nil }
            node = parent
        }
        return nil
    }

    static func hasPaseoAncestor(_ p: Proc, _ byPid: [Int32: Proc]) -> Bool {
        var node = p
        for _ in 0..<64 {
            guard let parent = heads(node, byPid) else { return false }
            if paseoLauncher.matches(parent) { return true }
            node = parent
        }
        return false
    }

    static func groupOf(_ p: Proc, _ byPid: [Int32: Proc]) -> (key: String, root: Int32, session: String?, paseoAgent: String?) {
        var node = p
        var fallbackSession: (id: String, pid: Int32, created: Int64)?
        var fallbackPaseoChild: (pid: Int32, created: Int64)?
        for _ in 0..<64 {
            if let agent = node.paseoAgent {
                let session = fallbackSession?.id ?? node.session
                return (agent.isEmpty ? "pa?\(node.pid):\(node.created)" : "pa:" + agent, node.pid, session, agent)
            }
            if let session = node.session, fallbackSession == nil {
                fallbackSession = (session, node.pid, node.created)
            }
            // A non-Paseo agent launcher (agy, codex, claude, opencode, …) running under Paseo splits into its own
            // group even if PASEO_AGENT_ID could not be read; keep walking to prefer an outer PASEO_AGENT_ID or agent.
            if !paseoLauncher.matches(node), let launcher = launcherOf(node), launcher != paseoLauncher,
               hasPaseoAncestor(node, byPid) {
                fallbackPaseoChild = (node.pid, node.created)
            }
            guard let parent = heads(node, byPid) else { break }
            node = parent
        }
        if let child = fallbackPaseoChild {
            return ("pa?\(child.pid):\(child.created)", child.pid, fallbackSession?.id, "")
        }
        if let s = fallbackSession {
            return (s.id.isEmpty ? "s?\(s.pid):\(s.created)" : "s:" + s.id, s.pid, s.id, nil)
        }
        // The head: an app's pieces are one group (the Mac starts an app's helpers and services from launchd too).
        return (node.appPath.map { "a:" + $0 } ?? "p:\(node.pid):\(node.created)", node.pid, nil, nil)
    }

    /// The heads of busy groups that no parent ties to their starter, each with its group's busiest process: work a
    /// Claude session or Paseo agent started from a shell that has since exited (`timeout … python`, 2026-11-10). On a
    /// Mac such work is handed to launchd, so a head under launchd counts too, unless it is an app or a system program.
    public static func orphans(_ procs: [Proc]) -> [Int32: Int32] {
        let byPid = index(procs)
        var heads: [Int32: Int32] = [:]
        var orphan: [Int32: Bool] = [:]
        for p in procs where p.used > 0 && !isSystem(p.pid) {
            let (_, root, session, paseoAgent) = groupOf(p, byPid)
            guard session == nil, paseoAgent == nil, let head = byPid[root] else { continue }
            let isOrphan: Bool
            if let known = orphan[root] { isOrphan = known } else {
                let parent = byPid[head.parent]
                isOrphan = !isRoot(head) && head.appPath == nil && !isSystemProgram(head.path)
                    && (parent == nil || parent!.created > head.created && head.created > 0 || parent!.pid == 1)
                orphan[root] = isOrphan
            }
            if isOrphan, heads[root].flatMap({ byPid[$0] }).map({ $0.used < p.used }) ?? true { heads[root] = p.pid }
        }
        return heads
    }

    /// Programs of the system itself (daemons and agents launchd starts): never a session's work.
    static func isSystemProgram(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains { path.hasPrefix($0) }
    }

    private static let claudeVersionsNeedle: [UInt8] = Array("/claude/versions/".utf8)

    /// True when `path` is a native Claude Code versioned binary (`~/.local/share/claude/versions/<version>`,
    /// whose symlink `proc_pidpath` resolves to the version filename).
    public static func isClaudeVersionBinary(_ path: String) -> Bool {
        let utf8 = path.utf8
        let needle = claudeVersionsNeedle
        let nCount = needle.count
        guard utf8.count > nCount else { return false }
        func scan(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            let len = bytes.count
            var lastSlash = len - 1
            while lastSlash >= 0 && bytes[lastSlash] != 0x2F { lastSlash -= 1 }
            // Tail after the last '/' must be non-empty, and "/claude/versions/" must end right at `lastSlash`.
            guard lastSlash < len - 1 else { return false }
            let start = lastSlash - (nCount - 1)
            guard start >= 0 else { return false }
            for j in 0..<nCount {
                if asciiLowerByte(bytes[start + j]) != needle[j] { return false }
            }
            return true
        }
        if let result = utf8.withContiguousStorageIfAvailable(scan) { return result }
        return Array(utf8).withUnsafeBufferPointer(scan)
    }

    /// Program executable name for `path`, normalizing native Claude Code versioned binaries to `"claude"`.
    public static func executableName(for path: String) -> String {
        if isClaudeVersionBinary(path) { return "claude" }
        let utf8 = path.utf8
        guard !utf8.isEmpty else { return "" }
        var end = utf8.endIndex
        while end > utf8.startIndex {
            let prev = utf8.index(before: end)
            if utf8[prev] != 0x2F { break }
            end = prev
        }
        if end == utf8.startIndex { return "/" }
        var start = end
        while start > utf8.startIndex {
            let prev = utf8.index(before: start)
            if utf8[prev] == 0x2F { break }
            start = prev
        }
        if start == utf8.startIndex && end == utf8.endIndex { return path }
        return String(path[start..<end])
    }

    /// The outermost `.app` folder in a path.
    public static func appPath(_ path: String) -> String? {
        let utf8 = path.utf8
        guard utf8.count >= 4 else { return nil }
        func findOffset(_ bytes: UnsafeBufferPointer<UInt8>) -> Int? {
            let len = bytes.count
            if len >= 5 {
                let limit = len - 5
                var i = 0
                while i <= limit {
                    if bytes[i] == 0x2E // '.'
                        && asciiLowerByte(bytes[i + 1]) == 0x61 // 'a'
                        && asciiLowerByte(bytes[i + 2]) == 0x70 // 'p'
                        && asciiLowerByte(bytes[i + 3]) == 0x70 // 'p'
                        && bytes[i + 4] == 0x2F // '/'
                    {
                        return i
                    }
                    i += 1
                }
            }
            let tail = len - 4
            if bytes[tail] == 0x2E
                && asciiLowerByte(bytes[tail + 1]) == 0x61
                && asciiLowerByte(bytes[tail + 2]) == 0x70
                && asciiLowerByte(bytes[tail + 3]) == 0x70
            {
                return tail
            }
            return nil
        }
        let matchOffset: Int?
        if let fast = utf8.withContiguousStorageIfAvailable(findOffset) {
            matchOffset = fast
        } else {
            matchOffset = Array(utf8).withUnsafeBufferPointer(findOffset)
        }
        guard let offset = matchOffset else { return nil }
        let idx = utf8.index(utf8.startIndex, offsetBy: offset)
        return String(path[..<idx]) + ".app"
    }

    /// Name-only lookup for CLI tools. App paths and aggregated services have separate sources.
    public static func hasLogo(_ program: String) -> Bool { runtimeMark(program) != nil }

    static func runtimeMark(_ program: String) -> ProgramIcon.Mark? {
        let name = asciiLowercased(program)
        switch name {
        case "node": return .node
        case "bun": return .bun
        case "deno": return .deno
        case "cargo", "rustc", "rust-analyzer", "clippy-driver": return .rust
        case "swift", "swiftc", "swift-frontend", "sourcekit-lsp": return .swift
        case "go", "gopls": return .go
        case "java", "javaw", "javac": return .java
        case "kotlin", "kotlinc": return .kotlin
        case "ruby", "rubyw": return .ruby
        case "php", "php-cgi": return .php
        case "dotnet": return .dotnet
        case "lua": return .lua
        case "perl": return .perl
        case "julia": return .julia
        case "rscript": return .r
        case "clang", "clang++", "cc", "c++", "gcc", "g++", "ld", "lld": return .clang
        case "git": return .git
        case "docker": return .docker
        case "ffmpeg", "ffprobe": return .ffmpeg
        case "rg": return .ripgrep
        default: return name.hasPrefix("python") && isPython(name) ? .python : nil
        }
    }

    public static func isPython(_ program: String) -> Bool {
        program.range(of: #"^pythonw?(\d+(\.\d+)?)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A Claude Code session's `claude` (the desktop app's own processes take no --output-format) and the session it
    /// resumes: its id, "" without one, nil for no session.
    public static func sessionOf(_ commandLine: String) -> String? {
        guard commandLine.contains("--output-format") else { return nil }
        let pattern = #"--resume\s+"?([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: commandLine, range: NSRange(commandLine.startIndex..., in: commandLine)),
              let id = Range(match.range(at: 1), in: commandLine) else { return "" }
        return String(commandLine[id])
    }

    static let sessionName = Array("CLAUDE_CODE_SESSION_ID=".utf8)
    static let codexThreadName = Array("CODEX_THREAD_ID=".utf8)
    static let paseoAgentName = Array("PASEO_AGENT_ID=".utf8)

    /// The variable's value in an environment block ("NAME=value\0…"), when it is an id (36 characters).
    public static func findSession(_ block: [UInt8]) -> String? { findID(block[...], sessionName) }
    public static func findCodexThread(_ block: [UInt8]) -> String? { findID(block[...], codexThreadName) }
    public static func findPaseoAgent(_ block: [UInt8]) -> String? { findID(block[...], paseoAgentName) }

    static func findID(_ block: ArraySlice<UInt8>, _ name: [UInt8]) -> String? {
        var at = block.startIndex
        while at + name.count + 36 <= block.endIndex {
            defer { at += 1 }
            guard at == block.startIndex || block[at - 1] == 0, block[at..<(at + name.count)].elementsEqual(name) else { continue }
            let value = block[(at + name.count)..<(at + name.count + 36)]
            guard value.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) || $0 == 45 }),
                  let id = String(bytes: value, encoding: .ascii), UUID(uuidString: id) != nil else { return nil }
            return id
        }
        return nil
    }

    /// Process id → session id from the mods' reports in the bridge folder written in the last two minutes (a session
    /// the desktop app started fresh has no id on its command line; its mod names its process).
    public static func readSessionPids(folder: URL, now: Date = Date()) -> [Int32: String] {
        var found: [Int32: String] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "json" {
            guard let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(written) < 120,
                  let data = try? Data(contentsOf: file),
                  let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (report["pid"] as? NSNumber)?.int32Value, pid > 0,
                  let id = report["sessionId"] as? String, UUID(uuidString: id) != nil else { continue }
            found[pid] = id
        }
        return found
    }
}
