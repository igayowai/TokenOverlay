import Darwin
import Foundation

/// Port of the Windows ClaudeModSetup (ClaudeModSetup.cs; spec docs/port-spec/cache.md §2.5). The partner Claude Code
/// plugin (src/claude-mod: cache pings, compaction before a lapse, turn-end compaction asked by the overlay) ships in the
/// app (`Contents/Resources/claude-mod`). Switched on from the menu (off by default, after a confirmation), Claude Code
/// registers a folder as a folder marketplace and installs the plugin from it; Claude Code reads it where it lies
/// ("loads in place"), so an overlay update reaches every session started after it.
///
/// Mac difference (spec risk R7): the registered folder is `<data>/claude-mod` (data = ~/Library/Application Support/
/// TokenOverlay), a copy of the bundled one refreshed while the plugin is on, not the app bundle itself: an app run
/// from Downloads is translocated to a random read-only path, and moving the app would break the registration.
public enum ClaudeModSetup {
    public static let marketplace = "tokenoverlay"
    public static let plugin = "tokenoverlay-cache@tokenoverlay"
    public static let missingFiles = "확장 파일이 오버레이 폴더에 없음"

    public enum State: Equatable, Sendable { case noClaudeCode, off, on, otherFolder }

    /// `~/Library/Application Support/TokenOverlay/claude-mod`: the folder registered with Claude Code.
    public static var installedFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TokenOverlay/claude-mod", isDirectory: true)
    }

    /// The copy inside the app (`Contents/Resources/claude-mod`), nil when the app carries none (a debug run).
    public static func bundledFolder(bundle: Bundle = .main) -> URL? {
        guard let folder = bundle.resourceURL?.appendingPathComponent("claude-mod", isDirectory: true),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent(".claude-plugin/marketplace.json").path)
        else { return nil }
        return folder
    }

    // MARK: state (from the Claude settings alone, no Claude Code run)

    /// On when the marketplace is this overlay's folder and the plugin is enabled; another folder (a development copy,
    /// an old install) counts as someone else's.
    public static func read(settingsPath: String, folder: String) -> State {
        guard let data = FileManager.default.contents(atPath: settingsPath),
              let root = (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed, .fragmentsAllowed])) as? [String: Any]
        else { return .off }
        let path = (((root["extraKnownMarketplaces"] as? [String: Any])?[marketplace] as? [String: Any])?["source"]
            as? [String: Any])?["path"] as? String
        let enabled = ClaudeLogJSON.isTrue((root["enabledPlugins"] as? [String: Any])?[plugin])
        guard let path, enabled else { return .off }
        return sameFolder(path, folder) ? .on : .otherFolder
    }

    public static func status(cli: String?, settingsPath: String = TelemetrySetup.claudeSettingsURL().path,
                              folder: String = installedFolder.path) -> State {
        cli == nil ? .noClaudeCode : read(settingsPath: settingsPath, folder: folder)
    }

    /// Same folder: compares kernel device+inode (`stat`) when both folders exist on disk (accurate across symlinks,
    /// `/var` vs `/private/var`, and case-sensitive APFS volumes), falling back to volume-aware path comparison otherwise.
    static func sameFolder(_ a: String, _ b: String) -> Bool {
        var stA = stat(), stB = stat()
        if stat(a, &stA) == 0 && stat(b, &stB) == 0 {
            return stA.st_dev == stB.st_dev && stA.st_ino == stB.st_ino
        }
        let urlA = URL(fileURLWithPath: a).resolvingSymlinksInPath().standardizedFileURL
        let urlB = URL(fileURLWithPath: b).resolvingSymlinksInPath().standardizedFileURL
        func normal(_ url: URL) -> String {
            var text = url.path
            while text.count > 1 && text.hasSuffix("/") { text.removeLast() }
            return text
        }
        let na = normal(urlA), nb = normal(urlB)
        let caseSensitive = isCaseSensitiveVolume(for: urlA) ?? isCaseSensitiveVolume(for: urlB) ?? false
        return caseSensitive ? na == nb : na.caseInsensitiveCompare(nb) == .orderedSame
    }

    private static func isCaseSensitiveVolume(for url: URL) -> Bool? {
        var current = url
        while true {
            if let values = try? current.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]),
               let sensitive = values.volumeSupportsCaseSensitiveNames {
                return sensitive
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return nil }
            current = parent
        }
    }

    // MARK: switching

    /// The steps, each a Claude Code command. Adding the marketplace again from another folder moves it (and the plugin
    /// installed from it) to this one; removing what is not there is not an error worth stopping for.
    public static func steps(enabled: Bool, folder: String) -> [[String]] {
        enabled
            ? [["plugin", "marketplace", "add", folder], ["plugin", "install", plugin]]
            : [["plugin", "uninstall", plugin], ["plugin", "marketplace", "remove", marketplace]]
    }

    /// Runs the steps with the given Claude Code; returns what Claude Code said when a step failed, nil when all went.
    /// `run` runs one step (arguments, timeout) and gives its exit code and last output line.
    public static func set(enabled: Bool, cli: String, folder: String = installedFolder.path, timeout: TimeInterval = 60,
                           run: ((String, [String], TimeInterval) -> (code: Int32, output: String))? = nil,
                           log: ((String) -> Void)? = nil) -> String? {
        if enabled && !FileManager.default.fileExists(atPath: folder + "/.claude-plugin/marketplace.json") { return missingFiles }
        let run = run ?? runCLI
        for step in steps(enabled: enabled, folder: folder) {
            let (code, output) = run(cli, step, timeout)
            log?("\(step.prefix(3).joined(separator: " ")) → \(code)")
            // Switching off what is already gone: "not found" is the state wanted.
            if code != 0 && !(!enabled && output.range(of: "not found", options: .caseInsensitive) != nil) {
                return output.isEmpty ? "Claude Code가 \(code)(으)로 끝남" : output
            }
        }
        return nil
    }

    /// Uninstalling the overlay (Windows ClaudeModSetup.Uninstall): only a registration of this overlay's own folder is
    /// taken out. Returns the failure reason when uninstall failed, or nil when removed (or already off / other folder).
    @discardableResult
    public static func uninstall(cli: String? = findCLI(), settingsPath: String = TelemetrySetup.claudeSettingsURL().path,
                                 folder: String = installedFolder.path, timeout: TimeInterval = 20,
                                 run: ((String, [String], TimeInterval) -> (code: Int32, output: String))? = nil,
                                 log: ((String) -> Void)? = nil) -> String? {
        guard let cli, status(cli: cli, settingsPath: settingsPath, folder: folder) == .on else { return nil }
        if let failed = set(enabled: false, cli: cli, folder: folder, timeout: timeout, run: run, log: log) {
            log?("claude mod not removed: \(failed)")
            return failed
        }
        return nil
    }

    /// Runs Claude Code once (no shell, no input) and returns its exit code and the last non-empty output line
    /// ("✔ Successfully …" / "✘ Failed …"); -1 "Claude Code가 응답하지 않음" after the timeout.
    public static func runCLI(_ cli: String, _ arguments: [String], _ timeout: TimeInterval) -> (code: Int32, output: String) {
        final class PipeDrain: @unchecked Sendable {
            private let lock = NSLock()
            private let handle: FileHandle
            private var data = Data()
            private var closed = false
            private var eofSignaled = false
            let eof = DispatchSemaphore(value: 0)

            init(_ handle: FileHandle) {
                self.handle = handle
                let fd = handle.fileDescriptor
                let flags = fcntl(fd, F_GETFL)
                if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
            }

            func start() {
                handle.readabilityHandler = { [weak self] _ in
                    self?.drainAvailable()
                }
            }

            func drainAvailable() {
                lock.lock()
                defer { lock.unlock() }
                guard !closed else { return }
                let fd = handle.fileDescriptor
                var buf = [UInt8](repeating: 0, count: 65536)
                while true {
                    let n = Darwin.read(fd, &buf, buf.count)
                    if n > 0 {
                        data.append(buf, count: n)
                    } else if n == 0 {
                        handle.readabilityHandler = nil
                        signalEOFLocked()
                        return
                    } else if errno == EINTR {
                        continue
                    } else if errno == EAGAIN || errno == EWOULDBLOCK {
                        return
                    } else {
                        handle.readabilityHandler = nil
                        signalEOFLocked()
                        return
                    }
                }
            }

            func finish() -> Data {
                drainAvailable()
                lock.lock()
                defer { lock.unlock() }
                handle.readabilityHandler = nil
                if !closed {
                    closed = true
                    try? handle.close()
                }
                signalEOFLocked()
                return data
            }

            func closeNow() {
                lock.lock()
                defer { lock.unlock() }
                handle.readabilityHandler = nil
                if !closed {
                    closed = true
                    try? handle.close()
                }
                signalEOFLocked()
            }

            private func signalEOFLocked() {
                if !eofSignaled {
                    eofSignaled = true
                    eof.signal()
                }
            }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        let outDrain = PipeDrain(out.fileHandleForReading)
        let errDrain = PipeDrain(err.fileHandleForReading)
        outDrain.start()
        errDrain.start()
        defer {
            outDrain.closeNow()
            errDrain.closeNow()
        }
        do {
            try process.run()
        } catch {
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            return (-1, "Claude Code를 실행하지 못했음")
        }
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        if terminated.wait(timeout: .now() + max(timeout, 0)) == .timedOut {
            let pid = process.processIdentifier
            process.terminate()
            if terminated.wait(timeout: .now() + 1.5) == .timedOut, process.isRunning, pid > 0 {
                kill(pid, SIGKILL)
                _ = terminated.wait(timeout: .now() + 1)
            }
            return (-1, "Claude Code가 응답하지 않음")
        }
        let drainDeadline = DispatchTime.now() + 0.25
        _ = outDrain.eof.wait(timeout: drainDeadline)
        _ = errDrain.eof.wait(timeout: drainDeadline)
        let text = String(decoding: outDrain.finish(), as: UTF8.self) + "\n" + String(decoding: errDrain.finish(), as: UTF8.self)
        return (process.terminationStatus, lastLine(text))
    }

    static func lastLine(_ text: String) -> String {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.last { !$0.isEmpty } ?? ""
    }

    // MARK: Claude Code lookup

    /// The newest Claude Code the desktop app ships (`~/Library/Application Support/Claude/claude-code/<version>/<build>/
    /// claude.app/Contents/MacOS/claude`, Windows ClaudeTokenRenewal.FindCli), else a command-line install
    /// (ClaudeUsage.findCLI: Homebrew, /usr/local, ~/.local, ~/.claude/local, PATH).
    public static func findCLI(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               fileManager: FileManager = .default) -> String? {
        return ClaudeUsage.findDesktopCLI(home: home, fileManager: fileManager)
            ?? ClaudeUsage.findCLI(home: home, fileManager: fileManager)
    }

    // MARK: staging the registered copy

    /// Makes `target` an exact copy of `source` (the plugin files only: no `types` folder, no `*.test.ts`, as the
    /// Windows build copies them). Returns whether anything changed. Throws on a file error.
    @discardableResult
    public static func stage(from source: URL, to target: URL) throws -> Bool {
        let manager = FileManager.default
        let wanted = files(in: source)
        var changed = false
        for relative in wanted {
            let from = source.appendingPathComponent(relative), to = target.appendingPathComponent(relative)
            let data = try Data(contentsOf: from)
            if manager.contents(atPath: to.path) == data { continue }
            try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: to, options: .atomic)
            changed = true
        }
        let keep = Set(wanted)
        for relative in files(in: target) where !keep.contains(relative) {
            try manager.removeItem(at: target.appendingPathComponent(relative))
            changed = true
        }
        return changed
    }

    /// The plugin's files under `folder`, as relative paths.
    static func files(in folder: URL) -> [String] {
        let manager = FileManager.default
        guard let walker = manager.enumerator(atPath: folder.path) else { return [] }
        var found: [String] = []
        while let relative = walker.nextObject() as? String {
            let name = (relative as NSString).lastPathComponent
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: folder.appendingPathComponent(relative).path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                if name == "types" || name == "node_modules" { walker.skipDescendants() }
                continue
            }
            if name.hasSuffix(".test.ts") || name == ".DS_Store" { continue }
            found.append(relative)
        }
        return found.sorted()
    }
}
