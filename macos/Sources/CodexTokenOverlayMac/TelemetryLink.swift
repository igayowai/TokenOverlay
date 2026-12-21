import Darwin
import Foundation
import CodexTokenCore

/// Points Claude Code and Codex at the local model-rate receiver (Windows TelemetrySetup.SetEnabled): first run
/// connects, every later start reconnects an app that is Off; an app with another exporter (Conflict) is left alone.
/// User decision 2026-12-05: write both ~/.claude/settings.json (env keys) and ~/.codex/config.toml (managed [otel]
/// block — the one approved exception to "~/.codex is read-only"). Each file is copied to the backup folder before
/// it is first changed, and a change is written only when the new text differs from the old by our keys alone.
enum TelemetryLink {
    static let backupFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/TokenOverlay/backups", isDirectory: true)

    private struct FileStamp: Equatable {
        var sec: Int
        var nsec: Int
        var size: Int64
        var ino: UInt64
    }

    private static let queueKey = DispatchSpecificKey<UInt8>()
    private static let ioQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "TokenOverlay.telemetry.io", qos: .utility)
        queue.setSpecific(key: queueKey, value: 1)
        return queue
    }()
    private static let stateLock = NSLock()
    private static var cancelled = false
    private static var uninstalling = false

    /// True while uninstall preparation is running; blocks all reconnect attempts including `ensure(force: true)`.
    static var isUninstalling: Bool { stateLock.withLock { uninstalling } }
    private static var isCancelled: Bool { stateLock.withLock { cancelled } }

    private static func shouldAbort(force: Bool) -> Bool {
        stateLock.withLock { uninstalling || (!force && cancelled) }
    }

    private static func runSerialized<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return body()
        }
        return ioQueue.sync(execute: body)
    }

    struct Outcome {
        var claude: TelemetryLinkState?
        var codex: TelemetryLinkState?
        var problems: [String] = []
        var menuText: String { TelemetrySetup.menuText(claude: claude, codex: codex) }
    }

    /// Cancels any pending startup `ensure()` so it cannot re-apply telemetry settings after uninstall starts.
    static func cancel() {
        stateLock.withLock { cancelled = true }
    }

    /// Locks out all telemetry writes (including `ensure(force: true)`) until `endUninstall()` is called.
    static func beginUninstall() {
        stateLock.withLock {
            uninstalling = true
            cancelled = true
        }
    }

    /// Releases the uninstall lock while keeping `cancelled = true` so automatic reconnect remains blocked.
    static func endUninstall() {
        stateLock.withLock {
            uninstalling = false
        }
    }

    static func status() -> Outcome {
        runSerialized { statusLocked() }
    }

    private static func statusLocked() -> Outcome {
        let state = TelemetrySetup.status()
        return Outcome(claude: state.claude, codex: state.codex)
    }

    /// Serializes the startup status check and `ensure()` in one ioQueue pass so `disconnect()` cannot interleave.
    static func ensureOnLaunch() -> (before: Outcome, after: Outcome) {
        runSerialized {
            let before = statusLocked()
            guard !shouldAbort(force: false) else { return (before, before) }
            let after = ensureLocked(force: false)
            return (before, after)
        }
    }

    /// Connects every app that is Off. Returns the states after.
    /// Pass `force: true` for an explicit user-triggered reconnect (clears any prior uninstall cancel, unless an
    /// uninstall is currently in progress).
    @discardableResult
    static func ensure(force: Bool = false) -> Outcome {
        let blocked: Bool = stateLock.withLock {
            if uninstalling { return true }
            if force { cancelled = false }
            return false
        }
        if blocked {
            return runSerialized { statusLocked() }
        }
        return runSerialized { ensureLocked(force: force) }
    }

    private static func ensureLocked(force: Bool) -> Outcome {
        if shouldAbort(force: force) { return statusLocked() }
        var outcome = Outcome()
        outcome.claude = connectClaude(force: force, &outcome.problems)
        outcome.codex = connectCodex(force: force, &outcome.problems)
        return outcome
    }

    /// TelemetrySetup.SetEnabled(false) on the real files (menu: 프로그램 삭제 준비). Checks run the same code on
    /// temporary folders (TelemetryUnlink).
    static func disconnect() -> Outcome {
        cancel()
        return runSerialized { disconnectLocked() }
    }

    /// Alias for `disconnect()`.
    static func unlink() -> Outcome { disconnect() }

    /// Cancels any pending `ensure()`, runs `disconnect()` on `ioQueue`, and delivers the outcome on the main thread.
    static func disconnectAsync(completion: @escaping (Outcome) -> Void) {
        cancel()
        ioQueue.async {
            let outcome = disconnectLocked()
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    private static func disconnectLocked() -> Outcome {
        let result = TelemetryUnlink.disconnect(claudeSettings: TelemetrySetup.claudeSettingsURL(),
                                                codexConfig: TelemetrySetup.codexConfigURL(), backupFolder: backupFolder)
        return Outcome(claude: result.claude, codex: result.codex, problems: result.problems)
    }

    // MARK: Claude

    private static func connectClaude(force: Bool, _ problems: inout [String]) -> TelemetryLinkState? {
        let rawURL = TelemetrySetup.claudeSettingsURL()
        let installed = FileManager.default.fileExists(atPath: rawURL.deletingLastPathComponent().path)
        let resolvedPath = URL(fileURLWithPath: rawURL.path).resolvingSymlinksInPath().path
        let resolvedURL = URL(fileURLWithPath: resolvedPath)
        let rawOwnershipURL = TelemetrySetup.claudeOwnershipURL(settings: rawURL)
        let resolvedOwnershipPath = URL(fileURLWithPath: rawOwnershipURL.path).resolvingSymlinksInPath().path
        let resolvedOwnershipURL = URL(fileURLWithPath: resolvedOwnershipPath)

        let initialOwnership: String?
        switch TelemetryUnlink.readOptionalUTF8(resolvedOwnershipURL) {
        case .missing: initialOwnership = nil
        case .text(let text): initialOwnership = text
        case .unreadable:
            problems.append("Claude 계측 소유권 기록을 읽지 못함")
            return statusLocked().claude
        }

        var backedUp = false
        var ownershipMutated = false
        func restoreOwnershipIfMutated() {
            guard ownershipMutated else { return }
            ownershipMutated = false
            if let initialOwnership {
                try? writeNoResolve(initialOwnership, toPath: resolvedOwnershipPath)
            } else {
                try? FileManager.default.removeItem(atPath: resolvedOwnershipPath)
            }
        }

        for attempt in 0..<2 {
            if shouldAbort(force: force) {
                restoreOwnershipIfMutated()
                return statusLocked().claude
            }
            let stampBefore = fileStamp(resolvedPath)
            let old: String?
            switch TelemetryUnlink.readOptionalUTF8(resolvedURL) {
            case .missing: old = nil
            case .text(let text): old = text
            case .unreadable:
                restoreOwnershipIfMutated()
                problems.append("Claude 설정을 읽지 못함")
                return nil
            }
            let change: TelemetrySetup.ClaudeChange
            do {
                change = try TelemetrySetup.connectClaude(settings: old, ownership: initialOwnership, appInstalled: installed)
            } catch {
                restoreOwnershipIfMutated()
                problems.append("Claude 설정을 읽지 못함")
                return nil
            }
            guard let new = change.settings else {
                restoreOwnershipIfMutated()
                return change.state
            }
            guard onlyEnvAdded(old: old, new: new) else {
                restoreOwnershipIfMutated()
                problems.append("Claude 설정을 바꾸면 계측 말고 다른 것도 바뀌어서 쓰지 않음")
                return (try? TelemetrySetup.claudeState(settings: old, appInstalled: installed)) ?? nil
            }
            if shouldAbort(force: force) {
                restoreOwnershipIfMutated()
                return (try? TelemetrySetup.claudeState(settings: old, appInstalled: installed)) ?? nil
            }
            if fileStamp(resolvedPath) != stampBefore {
                if attempt == 0 { continue }
                restoreOwnershipIfMutated()
                problems.append("Claude 설정 파일이 동시에 변경되어 쓰지 않음")
                return statusLocked().claude
            }
            do {
                if old != nil && !backedUp {
                    try backup(resolvedPath: resolvedPath, labelURL: rawURL)
                    backedUp = true
                }
                // The record first: a settings file changed without it could not be undone precisely.
                switch change.ownership {
                case .write(let text):
                    try writeNoResolve(text, toPath: resolvedOwnershipPath)
                    ownershipMutated = true
                case .delete:
                    try? FileManager.default.removeItem(atPath: resolvedOwnershipPath)
                    ownershipMutated = true
                case .keep: break
                }
                if shouldAbort(force: force) {
                    restoreOwnershipIfMutated()
                    return (try? TelemetrySetup.claudeState(settings: old, appInstalled: installed)) ?? nil
                }
                // Re-verify stat immediately before final write: if modified during backup/ownership write, retry once.
                if fileStamp(resolvedPath) != stampBefore {
                    if attempt == 0 { continue }
                    restoreOwnershipIfMutated()
                    problems.append("Claude 설정 파일이 동시에 변경되어 쓰지 않음")
                    return statusLocked().claude
                }
                try writeNoResolve(new, toPath: resolvedPath)
            } catch {
                restoreOwnershipIfMutated()
                problems.append("Claude 설정을 쓰지 못함")
                return (try? TelemetrySetup.claudeState(settings: old, appInstalled: installed)) ?? nil
            }
            return change.state
        }
        restoreOwnershipIfMutated()
        return statusLocked().claude
    }

    /// True when `new` is `old` with only keys added under "env" (checked with the system's own JSON reader, apart
    /// from the setup code that made the text).
    static func onlyEnvAdded(old: String?, new: String) -> Bool {
        func object(_ text: String?) -> [String: Any]? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [:] }
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        }
        guard var before = object(old), var after = object(new) else { return false }
        let envBefore = before.removeValue(forKey: "env") as? [String: Any] ?? [:]
        guard let envAfter = after.removeValue(forKey: "env") as? [String: Any] else { return false }
        guard NSDictionary(dictionary: before).isEqual(to: after) else { return false }
        let ours = Set(TelemetrySetup.claudeEnvironment().map(\.key))
        for (key, value) in envBefore where !NSDictionary(dictionary: [key: value]).isEqual(to: [key: envAfter[key] as Any]) {
            return false
        }
        return envAfter.keys.allSatisfy { envBefore[$0] != nil || ours.contains($0) }
    }

    // MARK: Codex

    private static func connectCodex(force: Bool, _ problems: inout [String]) -> TelemetryLinkState? {
        let rawURL = TelemetrySetup.codexConfigURL()
        let installed = FileManager.default.fileExists(atPath: rawURL.deletingLastPathComponent().path)
        let resolvedPath = URL(fileURLWithPath: rawURL.path).resolvingSymlinksInPath().path
        let resolvedURL = URL(fileURLWithPath: resolvedPath)
        var backedUp = false
        for attempt in 0..<2 {
            if shouldAbort(force: force) { return statusLocked().codex }
            let stampBefore = fileStamp(resolvedPath)
            let old: String?
            switch TelemetryUnlink.readOptionalUTF8(resolvedURL) {
            case .missing: old = nil
            case .text(let text): old = text
            case .unreadable:
                problems.append("Codex 설정을 읽지 못함")
                return nil
            }
            let result = TelemetrySetup.connectCodex(config: old, appInstalled: installed)
            guard let new = result.config else { return result.state }
            // Appending only: everything that was there stays byte for byte.
            guard new.hasPrefix(old ?? "") else {
                problems.append("Codex 설정 끝에 덧붙이기만 할 수 없어서 쓰지 않음")
                return TelemetrySetup.codexState(config: old, appInstalled: installed)
            }
            if shouldAbort(force: force) {
                return TelemetrySetup.codexState(config: old, appInstalled: installed)
            }
            if fileStamp(resolvedPath) != stampBefore {
                if attempt == 0 { continue }
                problems.append("Codex 설정 파일이 동시에 변경되어 쓰지 않음")
                return statusLocked().codex
            }
            do {
                if old != nil && !backedUp {
                    try backup(resolvedPath: resolvedPath, labelURL: rawURL)
                    backedUp = true
                }
                if shouldAbort(force: force) {
                    return TelemetrySetup.codexState(config: old, appInstalled: installed)
                }
                // Re-verify stat immediately before final write: if modified during backup, retry once.
                if fileStamp(resolvedPath) != stampBefore {
                    if attempt == 0 { continue }
                    problems.append("Codex 설정 파일이 동시에 변경되어 쓰지 않음")
                    return statusLocked().codex
                }
                try writeNoResolve(new, toPath: resolvedPath)
            } catch {
                problems.append("Codex 설정을 쓰지 못함")
                return TelemetrySetup.codexState(config: old, appInstalled: installed)
            }
            return result.state
        }
        return statusLocked().codex
    }

    // MARK: files

    private static func fileStamp(_ resolvedPath: String) -> FileStamp? {
        var st = stat()
        guard stat(resolvedPath, &st) == 0 else { return nil }
        return FileStamp(sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec, size: st.st_size, ino: st.st_ino)
    }

    private static func backup(resolvedPath: String, labelURL: URL) throws {
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        // "claude-settings.json.<time>": the folder's leading dot dropped, so the copy is not a hidden file.
        let folder = labelURL.deletingLastPathComponent().lastPathComponent.drop { $0 == "." }
        let name = folder + "-" + labelURL.lastPathComponent + "." + stamp
        var destination = backupFolder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = backupFolder.appendingPathComponent(name + "." + UUID().uuidString.prefix(8))
        }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: resolvedPath), to: destination)
    }

    /// Writes atomically through a temporary file directly at the already-resolved path (no symlink re-resolution),
    /// preserving the existing file's permissions or defaulting to `0o600`.
    private static func writeNoResolve(_ text: String, toPath path: String, defaultMode: mode_t = 0o600) throws {
        let destination = URL(fileURLWithPath: path)
        var st = stat()
        let mode: mode_t = stat(path, &st) == 0 ? (st.st_mode & 0o777) : (defaultMode & 0o777)
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let tempPath = parent.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp").path
        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var closed = false
        do {
            if fchmod(fd, mode) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            let data = Data(text.utf8)
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < rawBuffer.count {
                    let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    written += count
                }
            }
            if close(fd) != 0 {
                closed = true
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            closed = true
            if rename(tempPath, path) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            if !closed { _ = Darwin.close(fd) }
            _ = Darwin.unlink(tempPath)
            throw error
        }
    }
}
