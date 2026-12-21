import Darwin
import Foundation

/// Paseo's agents compacted by the rule Antigravity's chats are (port of PaseoCompactor.cs, Windows 174ed1b; user on
/// Windows, 2026-12-05: "파세오에도 /compact 지원하는데 이거 오버레이에 구현 돼있나?", then "한 번 시험 후 자동"). Paseo turns a
/// "/compact" prompt into the provider's own compaction, with no answer turn: Codex thread/compact/start, OpenCode
/// session.compact, and agy's built-in compact command. An agent is due when it is idle with nothing it started still
/// running, its context is at least 300k, it was not just compacted, and it has been quiet 10 to 20 minutes (later, the
/// cache is likely cold; not worth it). Sent with `--behavior queue` so it never cuts a turn short, through Paseo's own
/// CLI so it works for agents not on screen too. Claude agents are left out (not tried; Claude's compaction is the mod's).
/// Not thread-safe apart from `enabled`: scan from one queue.
public final class PaseoCompactor {
    public static let providers = ["codex", "antigravity", "opencode"]
    /// The CLI the Paseo app ships (`paseo` on the PATH is a link to it).
    public static let defaultCLI = "/Applications/Paseo.app/Contents/Resources/bin/paseo"
    static let sendLimit: TimeInterval = 60
    static let historyRetention: TimeInterval = 24 * 60 * 60
    static let historyMaxEntries = 500

    /// One agent's reading for the probe: what the scan would decide, nothing sent.
    public struct Look: Equatable, Sendable {
        public var id: String, provider: String, status: String
        public var context: Int64?, compacted: Bool, quietMinutes: Double, waiting: Bool, due: Bool
    }

    /// Locates the `paseo` CLI executable in app bundles, standard local/Homebrew install paths, and `PATH`.
    public static func findCLI(fileManager: FileManager = .default,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = fileManager.homeDirectoryForCurrentUser.path
        var candidates = [
            defaultCLI,
            "\(home)/Applications/Paseo.app/Contents/Resources/bin/paseo",
            "\(home)/.local/bin/paseo",
            "/opt/homebrew/bin/paseo",
            "/usr/local/bin/paseo",
        ]
        if let path = environment["PATH"] {
            for dir in path.split(separator: ":") where !dir.isEmpty {
                candidates.append((String(dir) as NSString).appendingPathComponent("paseo"))
            }
        }
        return candidates.first { isExecutableFile($0, fileManager: fileManager) }
    }

    private static func isExecutableFile(_ path: String, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && fileManager.isExecutableFile(atPath: path)
    }

    private let source: PaseoSource
    private let agy: AntigravityCompactor
    private let openCode: OpenCodeSessionReader
    private let explicitCLI: String?
    private let customSend: ((String) -> String)?
    private let logPath: String?
    private let lock = NSLock()
    private var on = true
    /// Per agent, its last activity when a compaction was sent: one try per quiet spell, a failed one is not repeated.
    var sent: [String: (activity: Date, at: Date)] = [:]

    /// - Parameters:
    ///   - cli: explicit CLI path (when nil, `findCLI()` locates Paseo dynamically on each scan).
    ///   - send: carries one agent's /compact and returns what came back; nil runs Paseo's CLI (the checks pass a fake).
    ///   - logPath: a file each send appends one line to (short id, provider, context, quiet minutes, result).
    public init(source: PaseoSource = PaseoSource(), antigravityHome: String? = nil, openCodeDatabase: String? = nil,
                cli: String? = nil, logPath: String? = nil, send: ((String) -> String)? = nil) {
        self.source = source
        agy = AntigravityCompactor(home: antigravityHome ?? PaseoSource.defaultAntigravityHome, transport: .localServer)
        openCode = OpenCodeSessionReader(database: openCodeDatabase)
        self.explicitCLI = cli
        self.logPath = logPath
        self.customSend = send
    }

    /// The menu's switch (settings PaseoCompactEnabled, on by default); off, a scan reads and sends nothing.
    public var enabled: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }

    /// Due by the agent's record alone: a provider whose /compact Paseo hands on, idle, with a session, nothing it
    /// started still running, and quiet 10 to 20 minutes.
    public static func waiting(_ agent: PaseoAgent, _ agents: [PaseoAgent], now: Date) -> Bool {
        guard providers.contains(agent.provider), agent.status == "idle", !(agent.nativeID ?? "").isEmpty else { return false }
        let quiet = now.timeIntervalSince(agent.activity)
        guard quiet >= AntigravityCompactor.quiet, quiet < AntigravityCompactor.late else { return false }
        return !PaseoAgents.descendants(agents, of: agent.id).contains { $0.running }
    }

    /// Due once its chat is read too: at least 300k and not just compacted.
    public static func due(_ agent: PaseoAgent, _ agents: [PaseoAgent], context: Int64?, compacted: Bool, now: Date) -> Bool {
        waiting(agent, agents, now: now) && !compacted && (context ?? 0) >= AntigravityCompactor.at
    }

    public static func arguments(_ agentID: String) -> [String] {
        ["send", agentID, "--behavior", "queue", "--no-wait", "--json", "--prompt", "/compact"]
    }

    private func resolveCLI() -> String? {
        if let explicitCLI {
            return Self.isExecutableFile(explicitCLI) ? explicitCLI : nil
        }
        return Self.findCLI()
    }

    /// One pass: each due agent gets one /compact. Returns the lines logged.
    @discardableResult
    public func scan(now: Date = Date()) -> [String] {
        guard enabled, let executable = resolveCLI() else { return [] }
        defer { pruneHistory(now: now) }
        let agents = source.agents()
        var lines: [String] = []
        for agent in agents where Self.waiting(agent, agents, now: now) && sent[agent.id]?.activity != agent.activity {
            guard enabled else { break }
            let (context, compacted) = read(agent)
            guard Self.due(agent, agents, context: context, compacted: compacted, now: now) else { continue }
            guard enabled else { break }
            sent[agent.id] = (agent.activity, now)
            let result = customSend?(agent.id) ?? Self.run(cli: executable, arguments: Self.arguments(agent.id))
            let line = "\(Self.short(agent.id)) \(agent.provider) context \(context ?? 0) quiet "
                + String(format: "%.1f", now.timeIntervalSince(agent.activity) / 60) + " min → \(result)"
            log(line, at: now)
            lines.append(line)
        }
        return lines
    }

    func pruneHistory(now: Date) {
        sent = sent.filter { now.timeIntervalSince($0.value.at) <= Self.historyRetention }
        guard sent.count > Self.historyMaxEntries else { return }
        let excess = sent.count - Self.historyMaxEntries
        let oldest = sent.sorted { $0.value.at < $1.value.at }.prefix(excess)
        for (key, _) in oldest { sent.removeValue(forKey: key) }
    }

    /// For --paseo-compact-probe: each recent agent's reading and verdict, nothing sent.
    public func inspect(now: Date = Date()) -> [Look] {
        let agents = source.agents()
        return agents.filter { Self.providers.contains($0.provider) && now.timeIntervalSince($0.activity) < AntigravityCompactor.late + AntigravityCompactor.quiet }
            .map { agent in
                let (context, compacted) = read(agent)
                return Look(id: Self.short(agent.id), provider: agent.provider, status: agent.status, context: context, compacted: compacted,
                            quietMinutes: (now.timeIntervalSince(agent.activity) / 6).rounded() / 10,
                            waiting: Self.waiting(agent, agents, now: now),
                            due: Self.due(agent, agents, context: context, compacted: compacted, now: now))
            }
    }

    /// The agent's context now, and whether its newest entry is a compaction.
    private func read(_ agent: PaseoAgent) -> (context: Int64?, compacted: Bool) {
        guard let id = agent.nativeID, !id.isEmpty else { return (nil, false) }
        switch agent.provider {
        case "codex":
            // After a compaction the newest token count's context reads 0 (seen on Windows 2026-12-05).
            return (source.codexLog(id).flatMap { TokenLogMonitor.readLatest(path: $0)?.contextUsedTokens }, false)
        case "antigravity":
            guard let chat = agy.readChat(id) else { return (nil, false) }
            return (chat.context, chat.tail.newestType == AntigravitySteps.checkpoint || !chat.tail.answered)
        case "opencode":
            let read = openCode.read(id: id, title: nil)
            return (read.capsule == nil ? nil : read.contextUsed, openCode.compactedLast(id: id) != false)
        default:
            return (nil, false)
        }
    }

    /// Paseo's CLI, no window; returns its exit status (or the failure's kind), never its output.
    static func run(cli: String, arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return "not started" }
        if done.wait(timeout: .now() + sendLimit) == .timedOut {
            let pid = process.processIdentifier
            process.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut, process.isRunning, pid > 0 {
                kill(pid, SIGKILL)
                _ = done.wait(timeout: .now() + 1)
            }
            return "timed out"
        }
        return "exit \(process.terminationStatus)"
    }

    static func short(_ id: String) -> String { String(id.prefix(8)) }

    private func log(_ line: String, at: Date) {
        guard let logPath else { return }
        let data = Data((ISO8601DateFormatter().string(from: at) + " " + line + "\n").utf8)
        AppPaths.appendLog(data, to: logPath)
    }
}
