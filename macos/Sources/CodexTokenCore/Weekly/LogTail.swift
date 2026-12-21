import CryptoKit
import Darwin
import Foundation
import IOKit
import SystemConfiguration

/// Reads only what was added to append-only logs since the last pass and never takes a line still being written
/// (Windows WeeklyUsageMonitor.ScanFile / CodexWeeklyMonitor.ScanFile). `mark`: lines without it are not parsed.
public final class LogTail {
    private struct DirID: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    struct ScannedFile {
        let path: String
        let dev: dev_t
        let ino: ino_t
        let size: UInt64
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
    }

    private struct FileStampKey: Equatable {
        let dev: dev_t
        let ino: ino_t
        let size: UInt64
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
    }

    private(set) var offsets: [String: UInt64] = [:]
    private var lastScannedInode: [String: DirID] = [:]
    private var lastScannedStamp: [String: FileStampKey] = [:]
    private var lastSeenMtime: [String: Date] = [:]
    private var fsEventsEnabled = false
    private var watcher: AppDirectoryWatcher?
    private var watchedRequestedRoots: [String] = []
    private var hasCompletedFullScan = false
    private var hasSymlinks = false
    private var lastScanSince = Date.distantFuture
    private var lastWatchedGeneration: UInt64?
    private var lastScannedCanonicalRoots: [String] = []
    private var lastFullScanAt: TimeInterval?
    private let clock: () -> TimeInterval
    /// Safety fallback interval (seconds) when FSEvents watcher is healthy.
    var fsEventsFallbackInterval: TimeInterval = 300.0
    /// Test hook: number of full directory scans executed.
    var fullScanCount = 0
    /// Test hook: number of times `read(_:line:)` attempted to open a file handle.
    var readOpenCount = 0
    private let mark: Data

    init(mark: String, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.mark = Data(mark.utf8)
        self.clock = clock
    }

    public func enableFSEvents(roots: [URL]) {
        stopFSEvents()
        fsEventsEnabled = true
        watchedRequestedRoots = roots.map(\.path)
        watcher = AppDirectoryWatcher(roots: watchedRequestedRoots, suffix: ".jsonl", label: "TokenOverlay.logTailWatch")
        hasCompletedFullScan = false
        lastWatchedGeneration = nil
        lastScannedCanonicalRoots = []
        lastFullScanAt = nil
    }

    public func stopFSEvents() {
        fsEventsEnabled = false
        watchedRequestedRoots = []
        watcher?.stop()
        watcher = nil
        hasCompletedFullScan = false
        lastWatchedGeneration = nil
        lastScannedCanonicalRoots = []
        lastFullScanAt = nil
    }

    deinit {
        watcher?.stop()
    }

    /// Internal single-stat enumerator collecting `(path, dev, ino, size, mtime)` for all `*.jsonl` files under `root`.
    /// Uses `dirfd` + `d_type` + `fstatat`, skipping non-`.jsonl` `DT_REG` entries with zero `String` allocations while
    /// preserving symlink traversal, `(dev, ino)` cycle guards, and sorted DFS order.
    static func jsonlFilesWithStampChecked(under root: String) -> [ScannedFile]? {
        jsonlFilesWithStampCheckedMeta(under: root)?.files
    }

    /// Same as `jsonlFilesWithStampChecked(under:)`, also reporting whether any FSEvents-unsafe symlink entry
    /// (broken, external to `canonicalRoots`, or suffix-mismatched file alias) exists under `root`.
    static func jsonlFilesWithStampCheckedMeta(under root: String, canonicalRoots: [String]? = nil) -> (files: [ScannedFile], hasSymlinks: Bool)? {
        let resolved = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        var rootStat = stat()
        guard stat(resolved, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else { return nil }
        guard let rootDir = opendir(resolved) else { return nil }

        let canonicalRoot = AppDirectoryWatcher.canonicalPath(resolved)
        let rootsForCheck = canonicalRoots ?? [canonicalRoot]
        var files: [ScannedFile] = []
        var hasSymlinks = false
        var visitedDirs: Set<DirID> = [DirID(dev: rootStat.st_dev, ino: rootStat.st_ino)]
        var visitedFiles = Set<DirID>()

        var stack: [(path: String, preopened: UnsafeMutablePointer<DIR>?)] = [(resolved, rootDir)]
        while let item = stack.popLast() {
            let dir: UnsafeMutablePointer<DIR>
            if let preopened = item.preopened {
                dir = preopened
            } else if let opened = opendir(item.path) {
                dir = opened
            } else {
                continue
            }
            let fd = dirfd(dir)
            let base = item.path.hasSuffix("/") ? item.path : item.path + "/"
            var candidates: [(name: String, isRegularJsonl: Bool, isKnownSymlink: Bool, checkSymlink: Bool)] = []
            while let entry = readdir(dir) {
                let kind = Int32(entry.pointee.d_type)
                let len = Int(entry.pointee.d_namlen)
                withUnsafePointer(to: entry.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { namePtr in
                        if AppDirent.isDotOrDotDot(namePtr, len: len) { return }
                        if kind == DT_REG {
                            guard AppDirent.hasExactJsonlExtension(namePtr, len: len) else { return }
                            candidates.append((String(cString: namePtr), true, false, false))
                        } else if kind == DT_DIR {
                            candidates.append((String(cString: namePtr), false, false, false))
                        } else if kind == DT_LNK {
                            candidates.append((String(cString: namePtr), false, true, true))
                        } else if kind == DT_UNKNOWN {
                            candidates.append((String(cString: namePtr), false, false, true))
                        }
                    }
                }
            }
            candidates.sort { $0.name < $1.name }
            var subdirs: [String] = []
            for candidate in candidates {
                if candidate.checkSymlink, !hasSymlinks {
                    var isLink = candidate.isKnownSymlink
                    if !isLink {
                        var lst = stat()
                        if fstatat(fd, candidate.name, &lst, AT_SYMLINK_NOFOLLOW) == 0,
                           (lst.st_mode & S_IFMT) == S_IFLNK {
                            isLink = true
                        }
                    }
                    if isLink, AppDirectoryWatcher.isUnsafeSymlink(
                        base + candidate.name,
                        canonicalRoots: rootsForCheck,
                        linkMatchesSuffix: AppDirent.hasExactJsonlExtension(candidate.name),
                        targetMatchesSuffix: { AppDirent.hasExactJsonlExtension(($0 as NSString).lastPathComponent) }
                    ) {
                        hasSymlinks = true
                    }
                }
                var st = stat()
                guard fstatat(fd, candidate.name, &st, 0) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR {
                    let fullPath = base + candidate.name
                    if visitedDirs.insert(DirID(dev: st.st_dev, ino: st.st_ino)).inserted {
                        subdirs.append(fullPath)
                    }
                } else if mode == S_IFREG,
                          candidate.isRegularJsonl || AppDirent.hasExactJsonlExtension(candidate.name) {
                    let fullPath = base + candidate.name
                    guard visitedFiles.insert(DirID(dev: st.st_dev, ino: st.st_ino)).inserted else { continue }
                    files.append(ScannedFile(
                        path: fullPath,
                        dev: st.st_dev,
                        ino: st.st_ino,
                        size: UInt64(max(0, st.st_size)),
                        mtimeSec: st.st_mtimespec.tv_sec,
                        mtimeNsec: st.st_mtimespec.tv_nsec,
                        ctimeSec: st.st_ctimespec.tv_sec,
                        ctimeNsec: st.st_ctimespec.tv_nsec
                    ))
                }
            }
            closedir(dir)
            for sub in subdirs.reversed() { stack.append((sub, nil)) }
        }
        return (files, hasSymlinks)
    }

    /// Enumerates all `*.jsonl` files under `root` (following symlinked roots, subdirectories, and files safely via
    /// `(dev, ino)` cycle guards). Returns `nil` when `root`'s resolved path does not exist, is not a directory, or
    /// `opendir` fails (e.g. unmounted external volume or permission error).
    public static func jsonlFilesChecked(under root: String) -> [URL]? {
        jsonlFilesWithStampChecked(under: root)?.map { URL(fileURLWithPath: $0.path) }
    }

    public static func jsonlFiles(under root: String) -> [URL] {
        jsonlFilesChecked(under: root) ?? []
    }

    private static func isAccessibleDirectory(_ resolvedPath: String) -> Bool {
        var st = stat()
        guard stat(resolvedPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        return access(resolvedPath, R_OK | X_OK) == 0
    }

    private static func deduplicatedExistingDirectories(_ canonicalRoots: [String]) -> [String] {
        var existing: [String] = []
        var seen = Set<String>()
        for path in canonicalRoots where !path.isEmpty {
            if AppPaths.isDirectory(path), seen.insert(path).inserted {
                existing.append(path)
            }
        }
        return existing
    }

    /// Every `*.jsonl` under the roots changed since `since`; traverses symlinked roots, symlinked subdirectories, and
    /// symlinked `.jsonl` files while guarding against symlink cycles via `(dev, ino)`. Positions of files no longer
    /// there (or quiet, with `forgetQuiet`) are dropped. Returns `true` when the primary root (`roots.first`) was
    /// accessible and enumerated successfully.
    @discardableResult
    func scan(roots: [URL], since: Date, forgetQuiet: Bool, line: (String) -> Void) -> Bool {
        let nowTick = clock()
        let rootPaths = roots.map(\.path)
        let canonicalRoots = rootPaths.map { AppDirectoryWatcher.canonicalPath($0) }
        let existingCanonicalRoots = Self.deduplicatedExistingDirectories(canonicalRoots)
        let primaryAccessible = canonicalRoots.first.map { Self.isAccessibleDirectory($0) } ?? false

        if fsEventsEnabled,
           primaryAccessible,
           let primaryCanonical = canonicalRoots.first,
           let activeWatcher = watcher,
           activeWatcher.isHealthy,
           activeWatcher.allRequestedRootsWatched,
           activeWatcher.watchedRoots.first == primaryCanonical,
           activeWatcher.watchedRoots == existingCanonicalRoots,
           hasCompletedFullScan,
           !hasSymlinks,
           rootPaths == watchedRequestedRoots,
           canonicalRoots == lastScannedCanonicalRoots,
           since >= lastScanSince,
           let watchedGen = lastWatchedGeneration,
           let lastFull = lastFullScanAt,
           nowTick - lastFull < fsEventsFallbackInterval {
            let peek = activeWatcher.peekGeneration()
            if peek.generation == watchedGen && !peek.mustRescan {
                if forgetQuiet {
                    for path in Array(offsets.keys) {
                        let mtime: Date?
                        if let stamp = lastScannedStamp[path] {
                            mtime = Date(timeIntervalSince1970: TimeInterval(stamp.mtimeSec) + TimeInterval(stamp.mtimeNsec) / 1_000_000_000)
                        } else {
                            mtime = lastSeenMtime[path]
                        }
                        if let mtime, mtime < since {
                            offsets[path] = nil
                            lastScannedStamp[path] = nil
                            lastScannedInode[path] = nil
                            lastSeenMtime[path] = nil
                        }
                    }
                    lastScanSince = since
                }
                return true
            }
        }

        let watchesTheseRoots = fsEventsEnabled && rootPaths == watchedRequestedRoots
        if watchesTheseRoots {
            let needsRecreate: Bool
            if let activeWatcher = watcher {
                needsRecreate = !activeWatcher.isHealthy || activeWatcher.watchedRoots != existingCanonicalRoots
            } else {
                needsRecreate = !existingCanonicalRoots.isEmpty
            }
            if needsRecreate {
                watcher?.stop()
                watcher = nil
                if !existingCanonicalRoots.isEmpty {
                    watcher = AppDirectoryWatcher(roots: watchedRequestedRoots, suffix: ".jsonl", label: "TokenOverlay.logTailWatch")
                }
                hasCompletedFullScan = false
                lastWatchedGeneration = nil
                lastScannedCanonicalRoots = []
            }
        }
        let preScanGeneration: UInt64? = watchesTheseRoots ? watcher?.drain().generation : nil

        fullScanCount += 1
        var kept = Set<String>()
        var visitedFiles = Set<DirID>()
        var primarySucceeded = false
        var anySymlinks = false
        for (index, root) in roots.enumerated() {
            guard let walked = Self.jsonlFilesWithStampCheckedMeta(under: root.path, canonicalRoots: existingCanonicalRoots) else { continue }
            if index == 0 { primarySucceeded = true }
            if walked.hasSymlinks { anySymlinks = true }
            for file in walked.files {
                let path = file.path
                let fileID = DirID(dev: file.dev, ino: file.ino)
                guard visitedFiles.insert(fileID).inserted else { continue }
                if !forgetQuiet { kept.insert(path) }
                let mtime = Date(timeIntervalSince1970: TimeInterval(file.mtimeSec) + TimeInterval(file.mtimeNsec) / 1_000_000_000)
                guard mtime >= since else { continue }
                kept.insert(path)
                if let prevID = lastScannedInode[path], prevID != fileID {
                    // Replaced inode at the same path (same/smaller/larger size): reread from byte 0.
                    offsets[path] = 0
                    lastScannedStamp.removeValue(forKey: path)
                }
                let stamp = FileStampKey(
                    dev: file.dev,
                    ino: file.ino,
                    size: file.size,
                    mtimeSec: file.mtimeSec,
                    mtimeNsec: file.mtimeNsec,
                    ctimeSec: file.ctimeSec,
                    ctimeNsec: file.ctimeNsec
                )
                if offsets[path] == file.size {
                    if lastScannedStamp[path] == stamp {
                        lastSeenMtime[path] = mtime
                        continue
                    }
                    if let prevStamp = lastScannedStamp[path], prevStamp.size == file.size {
                        // Same inode and same size, but mtime or ctime changed: force a full reread from offset 0.
                        offsets[path] = 0
                    }
                }
                read(path, line: line)
                lastScannedInode[path] = fileID
                lastSeenMtime[path] = mtime
                if offsets[path] == file.size {
                    lastScannedStamp[path] = stamp
                } else {
                    lastScannedStamp.removeValue(forKey: path)
                }
            }
        }
        if primarySucceeded {
            for path in Array(offsets.keys) where !kept.contains(path) {
                offsets[path] = nil
                lastScannedStamp[path] = nil
                lastScannedInode[path] = nil
                lastSeenMtime[path] = nil
            }
            for path in Array(lastScannedStamp.keys) where !kept.contains(path) {
                lastScannedStamp[path] = nil
            }
            for path in Array(lastScannedInode.keys) where !kept.contains(path) {
                lastScannedInode[path] = nil
            }
            for path in Array(lastSeenMtime.keys) where !kept.contains(path) {
                lastSeenMtime[path] = nil
            }
            hasCompletedFullScan = watchesTheseRoots && (watcher?.isHealthy == true) && (watcher?.allRequestedRootsWatched == true)
            hasSymlinks = anySymlinks
            lastScanSince = since
            lastFullScanAt = nowTick
            lastWatchedGeneration = preScanGeneration
            lastScannedCanonicalRoots = canonicalRoots
        } else {
            hasCompletedFullScan = false
            lastWatchedGeneration = nil
            lastScannedCanonicalRoots = []
        }
        return primarySucceeded
    }

    func read(_ path: String, line: (String) -> Void) {
        readOpenCount += 1
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        guard let length = try? handle.seekToEnd() else { return }
        var offset = offsets[path] ?? 0
        if length < offset { offset = 0 }
        if length == offset { return }
        guard (try? handle.seek(toOffset: offset)) != nil else { return }
        var buffer = Data()
        while true {
            var gotMore = false
            autoreleasepool {
                guard let chunk = try? handle.read(upToCount: 128 * 1024), !chunk.isEmpty else { return }
                gotMore = true
                buffer.append(chunk)
                var start = buffer.startIndex
                while let newline = buffer[start...].firstIndex(of: UInt8(ascii: "\n")) {
                    let bytes = buffer[start..<newline]
                    if bytes.range(of: mark) != nil {
                        autoreleasepool {
                            if let text = String(data: bytes, encoding: .utf8) { line(text) }
                        }
                    }
                    start = buffer.index(after: newline)
                }
                offset += UInt64(start - buffer.startIndex)
                buffer = Data(buffer[start...])
            }
            if !gotMore { break }
        }
        offsets[path] = offset
    }
}
