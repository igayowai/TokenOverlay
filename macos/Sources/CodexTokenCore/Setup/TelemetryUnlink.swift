import Darwin
import Foundation

/// TelemetrySetup.SetEnabled(false) on the files (Windows: 프로그램 삭제 준비): takes back exactly the keys the overlay
/// added to Claude Code's settings.json and the managed block in Codex's config.toml. Each file is copied to the
/// backup folder before it changes, and a change is written only when the new text is the old one minus our part
/// (checked apart from the setup code that made it). The paths are parameters so checks run on temporary folders.
public enum TelemetryUnlink {
    public struct Outcome: Equatable {
        public var claude: TelemetryLinkState?
        public var codex: TelemetryLinkState?
        public var problems: [String] = []
        /// Files that were changed.
        public var written: [URL] = []
    }

    public enum OptionalFileRead: Equatable, Sendable {
        case missing
        case text(String)
        case unreadable
    }

    public struct FileStamp: Equatable, Sendable {
        public let dev: dev_t
        public let ino: ino_t
        public let size: off_t
        public let mtimeSec: Int
        public let mtimeNsec: Int
    }

    /// Resolves any symlinks in `path` once so callers can read, stat-verify, and write the exact same target path.
    public static func resolvePath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// Returns a `stat()` identity+mtime+size stamp for `path` (nil when absent or inaccessible).
    public static func fileStamp(_ path: String) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileStamp(
            dev: st.st_dev,
            ino: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }

    /// Reads a UTF-8 file when present. Only reports `.missing` when both the read fails with ENOENT/NoSuchFile
    /// and `lstat` confirms no entry (not even a dangling symlink) exists at `url`.
    public static func readOptionalUTF8(_ url: URL) -> OptionalFileRead {
        do {
            return .text(try String(contentsOf: url, encoding: .utf8))
        } catch {
            let ns = error as NSError
            let notFound = (ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError)
                || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT))
            var st = stat()
            if notFound && lstat(url.path, &st) != 0 && errno == ENOENT {
                return .missing
            }
            return .unreadable
        }
    }

    public static func disconnect(claudeSettings: URL, codexConfig: URL, backupFolder: URL,
                                  endpoint: String = TelemetryReceiver.defaultEndpoint) -> Outcome {
        disconnect(claudeSettings: claudeSettings, codexConfig: codexConfig, backupFolder: backupFolder,
                   endpoint: endpoint, beforeWrite: nil)
    }

    static func disconnect(claudeSettings: URL, codexConfig: URL, backupFolder: URL,
                           endpoint: String = TelemetryReceiver.defaultEndpoint,
                           beforeWrite: ((String) -> Void)?) -> Outcome {
        var outcome = Outcome()
        outcome.claude = disconnectClaude(claudeSettings, backupFolder: backupFolder, endpoint: endpoint,
                                          beforeWrite: beforeWrite, &outcome)
        outcome.codex = disconnectCodex(codexConfig, backupFolder: backupFolder, endpoint: endpoint,
                                        beforeWrite: beforeWrite, &outcome)
        return outcome
    }

    private static func disconnectClaude(_ url: URL, backupFolder: URL, endpoint: String,
                                         beforeWrite: ((String) -> Void)?, _ outcome: inout Outcome) -> TelemetryLinkState? {
        let manager = FileManager.default
        let installed = manager.fileExists(atPath: url.deletingLastPathComponent().path)
        let resolvedPath = resolvePath(url.path)
        let resolvedURL = URL(fileURLWithPath: resolvedPath)
        let ownershipURL = TelemetrySetup.claudeOwnershipURL(settings: url)

        for attempt in 0..<2 {
            let stampBefore = fileStamp(resolvedPath)
            let old: String?
            switch readOptionalUTF8(attempt == 0 ? url : resolvedURL) {
            case .missing: old = nil
            case .text(let text): old = text
            case .unreadable:
                outcome.problems.append("Claude 설정을 읽지 못함")
                return nil
            }
            let ownership: String?
            switch readOptionalUTF8(ownershipURL) {
            case .missing: ownership = nil
            case .text(let text): ownership = text
            case .unreadable:
                outcome.problems.append("Claude 계측 소유권 기록을 읽지 못함")
                return try? TelemetrySetup.claudeState(settings: old, endpoint: endpoint, appInstalled: installed)
            }
            let change: TelemetrySetup.ClaudeChange
            do {
                change = try TelemetrySetup.disconnectClaude(settings: old, ownership: ownership, endpoint: endpoint, appInstalled: installed)
            } catch {
                outcome.problems.append("Claude 설정을 읽지 못함")
                return nil
            }
            guard let new = change.settings else {
                if change.ownership == .delete { try? manager.removeItem(at: ownershipURL) }
                return change.state
            }
            guard onlyEnvRemoved(old: old, new: new, endpoint: endpoint) else {
                outcome.problems.append("Claude 설정에서 계측 말고 다른 것도 바뀌어서 쓰지 않음")
                return try? TelemetrySetup.claudeState(settings: old, endpoint: endpoint, appInstalled: installed)
            }
            beforeWrite?(resolvedPath)
            if fileStamp(resolvedPath) != stampBefore {
                if attempt == 0 { continue }
                outcome.problems.append("Claude 설정 파일이 동시에 변경되어 쓰지 않음")
                return try? TelemetrySetup.claudeState(settings: old, endpoint: endpoint, appInstalled: installed)
            }
            do {
                if old != nil { try backup(source: resolvedURL, labelURL: url, to: backupFolder) }
                try writeResolved(new, toResolvedPath: resolvedPath)
                outcome.written.append(url)
                // The record goes after the settings: a record left behind only makes a later connect add the same keys.
                if change.ownership == .delete { try? manager.removeItem(at: ownershipURL) }
            } catch {
                outcome.problems.append("Claude 설정을 쓰지 못함")
                return try? TelemetrySetup.claudeState(settings: old, endpoint: endpoint, appInstalled: installed)
            }
            return change.state
        }
        return nil
    }

    private static func disconnectCodex(_ url: URL, backupFolder: URL, endpoint: String,
                                        beforeWrite: ((String) -> Void)?, _ outcome: inout Outcome) -> TelemetryLinkState? {
        let installed = FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path)
        let resolvedPath = resolvePath(url.path)
        let resolvedURL = URL(fileURLWithPath: resolvedPath)

        for attempt in 0..<2 {
            let stampBefore = fileStamp(resolvedPath)
            let old: String?
            switch readOptionalUTF8(attempt == 0 ? url : resolvedURL) {
            case .missing: old = nil
            case .text(let text): old = text
            case .unreadable:
                outcome.problems.append("Codex 설정을 읽지 못함")
                return nil
            }
            let result = TelemetrySetup.disconnectCodex(config: old, endpoint: endpoint, appInstalled: installed)
            guard let new = result.config else { return result.state }
            guard onlyLinesRemoved(old: old ?? "", new: new) else {
                outcome.problems.append("Codex 설정에서 계측 블록만 뺄 수 없어서 쓰지 않음")
                return TelemetrySetup.codexState(config: old, endpoint: endpoint, appInstalled: installed)
            }
            beforeWrite?(resolvedPath)
            if fileStamp(resolvedPath) != stampBefore {
                if attempt == 0 { continue }
                outcome.problems.append("Codex 설정 파일이 동시에 변경되어 쓰지 않음")
                return TelemetrySetup.codexState(config: old, endpoint: endpoint, appInstalled: installed)
            }
            do {
                if old != nil { try backup(source: resolvedURL, labelURL: url, to: backupFolder) }
                try writeResolved(new, toResolvedPath: resolvedPath)
                outcome.written.append(url)
            } catch {
                outcome.problems.append("Codex 설정을 쓰지 못함")
                return TelemetrySetup.codexState(config: old, endpoint: endpoint, appInstalled: installed)
            }
            return result.state
        }
        return nil
    }

    /// True when `new` is `old` with only our env keys taken out (and `env` itself when it ends empty), read with the
    /// system's own JSON reader.
    static func onlyEnvRemoved(old: String?, new: String, endpoint: String) -> Bool {
        func object(_ text: String?) -> [String: Any]? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [:] }
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        }
        guard var before = object(old), var after = object(new) else { return false }
        let envBefore = before.removeValue(forKey: "env") as? [String: Any] ?? [:]
        let envAfter = after.removeValue(forKey: "env") as? [String: Any] ?? [:]
        guard NSDictionary(dictionary: before).isEqual(to: after) else { return false }
        let ours = Set(TelemetrySetup.claudeEnvironment(endpoint: endpoint).map(\.key))
        for (key, value) in envAfter {
            guard let was = envBefore[key], NSDictionary(dictionary: [key: was]).isEqual(to: [key: value]) else { return false }
        }
        return envBefore.keys.allSatisfy { envAfter[$0] != nil || ours.contains($0) }
    }

    /// True when every line of `new` is a line of `old`, in order, and something was taken out.
    static func onlyLinesRemoved(old: String, new: String) -> Bool {
        let before = old.components(separatedBy: "\n"), after = new.components(separatedBy: "\n")
        guard after.count < before.count else { return false }
        var index = before.startIndex
        for line in after {
            guard let found = before[index...].firstIndex(of: line) else { return false }
            index = before.index(after: found)
        }
        return true
    }

    private static func backup(source: URL, labelURL: URL, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let parent = labelURL.deletingLastPathComponent().lastPathComponent.drop { $0 == "." }
        var target = folder.appendingPathComponent(parent + "-" + labelURL.lastPathComponent + "." + stamp)
        if FileManager.default.fileExists(atPath: target.path) { target = target.appendingPathExtension("off") }
        try FileManager.default.copyItem(at: source, to: target)
    }

    /// Atomically writes `text` to `url` (resolving symlinks so a symlinked settings file is preserved in place),
    /// copying the target file's permissions via `stat()` or defaulting to `0o600` when creating a new file.
    public static func writePreservingMode(_ text: String, to url: URL, defaultMode: mode_t = 0o600) throws {
        try writeResolved(text, toResolvedPath: resolvePath(url.path), defaultMode: defaultMode)
    }

    private static func writeResolved(_ text: String, toResolvedPath destinationPath: String, defaultMode: mode_t = 0o600) throws {
        let destination = URL(fileURLWithPath: destinationPath)
        var st = stat()
        let mode: mode_t = stat(destinationPath, &st) == 0 ? (st.st_mode & 0o777) : (defaultMode & 0o777)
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
            if rename(tempPath, destinationPath) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            if !closed { _ = close(fd) }
            _ = unlink(tempPath)
            throw error
        }
    }
}
