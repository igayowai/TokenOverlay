import CoreServices
import Darwin
import Foundation

/// Crash-free, thread-safe `FSEventStream` directory watcher.
///
/// Registers a separate `@unchecked Sendable` `State` instance in `FSEventStreamContext` with
/// explicit `retain` / `release` callbacks so callbacks can never race with `AppDirectoryWatcher.deinit`
/// (and `stop()` / `deinit` never need `queue.sync`).
public final class AppDirectoryWatcher: @unchecked Sendable {
    public static let maxPendingPaths = 512

    public struct Snapshot: Equatable, Sendable {
        public var generation: UInt64
        public var lastEventAt: Date?
        public var changedPaths: [String]
        public var mustRescan: Bool

        public init(generation: UInt64, lastEventAt: Date?, changedPaths: [String], mustRescan: Bool) {
            self.generation = generation
            self.lastEventAt = lastEventAt
            self.changedPaths = changedPaths
            self.mustRescan = mustRescan
        }
    }

    private final class State: @unchecked Sendable {
        static let rescanFlags: Int =
            kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMount
            | kFSEventStreamEventFlagUnmount

        static let unhealthyFlags: Int =
            kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagUnmount

        static let dirStructureFlags: Int =
            kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemRenamed

        let lock = NSLock()
        let lowercasedSuffix: String?
        let onDeinit: (@Sendable () -> Void)?
        var generation: UInt64 = 0
        var lastEventAt: Date?
        var changedPaths: [String] = []
        var changedPathSet: Set<String> = []
        var mustRescan = false
        var healthy = false
        var stopped = false

        init(suffix: String?, onDeinit: (@Sendable () -> Void)? = nil) {
            if let suffix, !suffix.isEmpty {
                self.lowercasedSuffix = suffix.lowercased()
            } else {
                self.lowercasedSuffix = nil
            }
            self.onDeinit = onDeinit
        }

        deinit {
            onDeinit?()
        }

        func record(paths: [String], mustRescan rescan: Bool, unhealthy: Bool) {
            lock.withLock {
                guard !stopped else { return }
                generation &+= 1
                lastEventAt = Date()
                if unhealthy {
                    healthy = false
                }
                if rescan {
                    mustRescan = true
                    changedPaths.removeAll(keepingCapacity: false)
                    changedPathSet.removeAll(keepingCapacity: false)
                    return
                }
                guard !mustRescan else { return }
                for path in paths {
                    if changedPathSet.insert(path).inserted {
                        changedPaths.append(path)
                        if changedPaths.count > AppDirectoryWatcher.maxPendingPaths {
                            mustRescan = true
                            changedPaths.removeAll(keepingCapacity: false)
                            changedPathSet.removeAll(keepingCapacity: false)
                            return
                        }
                    }
                }
            }
        }
    }

    private let state: State
    private let queue: DispatchQueue
    private let streamLock = NSLock()
    private var stream: FSEventStreamRef?
    /// Resolved, deduplicated existing directory paths currently watched by the stream.
    public let watchedRoots: [String]
    /// True only when the requested roots list is non-empty and every requested root resolved to an existing directory
    /// included in `watchedRoots`.
    public let allRequestedRootsWatched: Bool

    public init(roots: [String], suffix: String? = nil, latency: CFTimeInterval = 0.15,
                label: String = "TokenOverlay.dirWatch") {
        self.state = State(suffix: suffix)
        self.queue = DispatchQueue(label: label, qos: .utility)
        let resolved = Self.resolveExistingDirectories(roots)
        self.watchedRoots = resolved.watched
        self.allRequestedRootsWatched = resolved.allWatched
        startStream(latency: latency)
    }

    public convenience init(roots: [URL], suffix: String? = nil, latency: CFTimeInterval = 0.15,
                            label: String = "TokenOverlay.dirWatch") {
        self.init(roots: roots.map(\.path), suffix: suffix, latency: latency, label: label)
    }

    /// Internal initializer with a `State.deinit` hook for leak-free lifecycle unit tests.
    init(roots: [String], suffix: String? = nil, latency: CFTimeInterval = 0.15,
         label: String = "TokenOverlay.dirWatch", onStateDeinit: (@Sendable () -> Void)?) {
        self.state = State(suffix: suffix, onDeinit: onStateDeinit)
        self.queue = DispatchQueue(label: label, qos: .utility)
        let resolved = Self.resolveExistingDirectories(roots)
        self.watchedRoots = resolved.watched
        self.allRequestedRootsWatched = resolved.allWatched
        startStream(latency: latency)
    }

    /// Resolves symlinks to the exact POSIX canonical path that `FSEventStream` emits
    /// (preserving `/private` prefixes that `URL.resolvingSymlinksInPath()` strips on macOS).
    public static func canonicalPath(_ path: String) -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(resolved, &buffer) != nil {
            return String(cString: buffer)
        }
        return resolved
    }

    /// Returns `true` when `linkPath` is unsafe for FSEvents-based skipping under `canonicalRoots`:
    /// - broken symlink / `realpath` failure
    /// - target resolves outside every root in `canonicalRoots`
    /// - `stat(target)` fails
    /// - non-directory symlink whose own name matches the watched suffix (`linkMatchesSuffix`) while its resolved
    ///   target does not (`!targetMatchesSuffix(target)`), e.g. `alias.jsonl -> real.txt`
    ///
    /// Valid internal directory symlinks and matching internal file symlinks return `false` because FSEvents watches
    /// `target` recursively inside `canonicalRoots` and emits `ItemIsSymlink` (`mustRescan = true`) on symlink edits.
    public static func isUnsafeSymlink(
        _ linkPath: String,
        canonicalRoots: [String],
        linkMatchesSuffix: Bool,
        targetMatchesSuffix: (String) -> Bool
    ) -> Bool {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(linkPath, &buffer) != nil else { return true }
        let target = String(cString: buffer)
        let insideRoot = canonicalRoots.contains { root in
            guard !root.isEmpty else { return false }
            if root == "/" { return target.hasPrefix("/") }
            let normalized = root.hasSuffix("/") ? String(root.dropLast()) : root
            return target == normalized || target.hasPrefix(normalized + "/")
        }
        guard insideRoot else { return true }
        var st = stat()
        guard stat(target, &st) == 0 else { return true }
        if (st.st_mode & S_IFMT) == S_IFDIR {
            return false
        }
        if linkMatchesSuffix {
            return !targetMatchesSuffix(target)
        }
        return false
    }

    private static func resolveExistingDirectories(_ roots: [String]) -> (watched: [String], allWatched: Bool) {
        guard !roots.isEmpty else { return ([], false) }
        var resolved: [String] = []
        var seen = Set<String>()
        var allMatched = true
        for root in roots {
            guard !root.isEmpty else {
                allMatched = false
                continue
            }
            let path = canonicalPath(root)
            if AppPaths.isDirectory(path) {
                if seen.insert(path).inserted {
                    resolved.append(path)
                }
            } else {
                allMatched = false
            }
        }
        return (resolved, allMatched && !resolved.isEmpty)
    }

    private func startStream(latency: CFTimeInterval) {
        guard !watchedRoots.isEmpty else { return }

        // Pass a retained reference into FSEventStreamContext with matching retain/release callbacks,
        // then balance our temporary +1 via `defer` so FSEventStream owns exactly one reference to `state`.
        let retainedInfo = Unmanaged.passRetained(state).toOpaque()
        defer { Unmanaged<State>.fromOpaque(retainedInfo).release() }

        var context = FSEventStreamContext(
            version: 0,
            info: retainedInfo,
            retain: { ptr in
                guard let ptr else { return nil }
                _ = Unmanaged<State>.fromOpaque(ptr).retain()
                return ptr
            },
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<State>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let state = Unmanaged<State>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self)
            var matched: [String] = []
            var rescan = false
            var unhealthy = false
            let suffix = state.lowercasedSuffix
            for index in 0..<count {
                let flag = Int(flags[index])
                if (flag & State.rescanFlags) != 0 {
                    rescan = true
                }
                if (flag & State.unhealthyFlags) != 0 {
                    unhealthy = true
                }
                if (flag & kFSEventStreamEventFlagItemIsDir) != 0 && (flag & State.dirStructureFlags) != 0 {
                    rescan = true
                }
                if (flag & kFSEventStreamEventFlagItemIsSymlink) != 0 {
                    rescan = true
                }
                if !rescan, let path = list[index] as? String {
                    if let suffix {
                        if path.lowercased().hasSuffix(suffix) {
                            matched.append(path)
                        }
                    } else {
                        matched.append(path)
                    }
                }
            }
            if !matched.isEmpty || rescan || unhealthy {
                state.record(paths: matched, mustRescan: rescan, unhealthy: unhealthy)
            }
        }

        let createFlags = UInt32(
            kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagNoDefer
            | kFSEventStreamCreateFlagWatchRoot
        )
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            watchedRoots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            createFlags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(created, queue)
        state.lock.withLock {
            if !state.stopped {
                state.healthy = true
            }
        }
        if FSEventStreamStart(created) {
            streamLock.withLock {
                stream = created
            }
        } else {
            state.lock.withLock {
                state.healthy = false
            }
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
        }
    }

    /// True while the underlying FSEventStream is running and has not seen `rootChanged` or `unmount`.
    public var isHealthy: Bool {
        state.lock.withLock { state.healthy && !state.stopped }
    }

    /// Non-destructive check of current event generation, last event timestamp, and rescan flag.
    public func peekGeneration() -> (generation: UInt64, lastEventAt: Date?, mustRescan: Bool) {
        state.lock.withLock {
            (state.generation, state.lastEventAt, state.mustRescan)
        }
    }

    /// Returns accumulated changed paths since the last drain and resets pending paths / `mustRescan`.
    public func drain() -> Snapshot {
        state.lock.withLock {
            let snap = Snapshot(
                generation: state.generation,
                lastEventAt: state.lastEventAt,
                changedPaths: state.changedPaths,
                mustRescan: state.mustRescan
            )
            state.changedPaths.removeAll(keepingCapacity: false)
            state.changedPathSet.removeAll(keepingCapacity: false)
            state.mustRescan = false
            return snap
        }
    }

    /// Stops and releases the FSEventStream safely (idempotent, thread-safe, never blocks on callback queue).
    public func stop() {
        let active: FSEventStreamRef? = streamLock.withLock {
            let current = stream
            stream = nil
            return current
        }
        state.lock.withLock {
            state.stopped = true
            state.healthy = false
        }
        guard let active else { return }
        FSEventStreamStop(active)
        FSEventStreamInvalidate(active)
        FSEventStreamRelease(active)
    }

    deinit {
        stop()
    }
}
