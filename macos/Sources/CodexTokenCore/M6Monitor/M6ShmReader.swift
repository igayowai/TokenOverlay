import Darwin
import Foundation

/// Direct non-variadic binding for read-only `shm_open(name, O_RDONLY)` on Darwin arm64/x86_64.
/// When `O_CREAT` is NOT set, Darwin `shm_open` never reads the variadic mode argument.
@_silgen_name("shm_open")
private func darwin_shm_open_readonly(_ name: UnsafePointer<CChar>, _ oflag: Int32) -> Int32

/// Fail-open, strictly read-only reader for Track 1 POSIX shared memory (`/m6_mon_v1`)
/// and live `m6-slots/slot.<pid>` files. Never creates, modifies, locks, or unlinks files,
/// and never spawns subprocesses.
public final class M6ShmReader {
    public static let defaultShmName = "/m6_mon_v1"
    public static let expectedMagic: UInt64 = 0x4D3654454C4D3031
    public static let expectedVersion: UInt32 = 1
    public static let pageSize = 4096
    public static let ringOffset = 128
    public static let entryStride = 128
    public static let maxRingCapacity: UInt32 = 16

    public static let defaultExternalSlotDir = "/Volumes/P5 PLUS 2TB/ai-data/cache/m6-slots"
    public static let defaultFallbackSlotDir = "/tmp/m6-slots-\(geteuid())"

    private let shmName: String
    private let externalSlotDir: String
    private let fallbackSlotDir: String
    private var mappedPtr: UnsafeMutableRawPointer?
    private var mappedSize: Int = 0
    private var mappedInode: UInt64 = 0
    private var mappedDev: UInt64 = 0

    public init(shmName: String = M6ShmReader.defaultShmName,
                externalSlotDir: String = M6ShmReader.defaultExternalSlotDir,
                fallbackSlotDir: String = M6ShmReader.defaultFallbackSlotDir) {
        self.shmName = shmName
        self.externalSlotDir = externalSlotDir
        self.fallbackSlotDir = fallbackSlotDir
    }

    deinit {
        unmap()
    }

    /// Releases any cached read-only SHM mapping so the next read re-attaches cleanly.
    public func unmap() {
        if let ptr = mappedPtr, mappedSize > 0 {
            munmap(ptr, mappedSize)
        }
        mappedPtr = nil
        mappedSize = 0
        mappedInode = 0
        mappedDev = 0
    }

    private func attachIfNeeded() -> Bool {
        if mappedPtr != nil { return true }
        let fd = shmName.withCString { darwin_shm_open_readonly($0, O_RDONLY) }
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= Self.pageSize else {
            return false
        }

        let mapSize = Int(min(st.st_size, Int64(Self.pageSize)))
        guard let ptr = mmap(nil, mapSize, PROT_READ, MAP_SHARED, fd, 0), ptr != MAP_FAILED else {
            return false
        }
        mappedPtr = ptr
        mappedSize = mapSize
        mappedInode = st.st_ino
        mappedDev = UInt64(bitPattern: Int64(st.st_dev))
        return true
    }

    /// Reads `/m6_mon_v1` read-only via persistent `mmap(PROT_READ, MAP_SHARED)` once attached
    /// (zero steady-state syscalls on fast ticks). Fail-open when SHM does not yet exist.
    /// Pass `verifyReconnect: true` on slow ticks to detect unlinked/recreated SHM objects (M01).
    public func readShm(verifyReconnect: Bool = false) -> M6ShmSnapshot {
        if verifyReconnect && mappedPtr != nil {
            let fd = shmName.withCString { darwin_shm_open_readonly($0, O_RDONLY) }
            if fd < 0 {
                unmap()
                return M6ShmSnapshot(available: false)
            }
            var st = stat()
            let ok = fstat(fd, &st) == 0 && st.st_size >= Self.pageSize
            let dev = UInt64(bitPattern: Int64(st.st_dev))
            let sameObject = ok && st.st_ino == mappedInode && dev == mappedDev
            close(fd)
            if !sameObject {
                unmap()
            }
        }

        guard attachIfNeeded(), let ptr = mappedPtr, mappedSize >= Self.pageSize else {
            return M6ShmSnapshot(available: false)
        }
        let buffer = UnsafeRawBufferPointer(start: ptr, count: mappedSize)
        if let parsed = Self.parse(buffer: buffer) {
            return parsed
        }
        // M01: zero/invalid magic or recreated segment -> unmap and attempt one clean reconnect
        unmap()
        guard attachIfNeeded(), let retryPtr = mappedPtr, mappedSize >= Self.pageSize else {
            return M6ShmSnapshot(available: false)
        }
        let retryBuffer = UnsafeRawBufferPointer(start: retryPtr, count: mappedSize)
        if let parsed = Self.parse(buffer: retryBuffer) {
            return parsed
        }
        unmap()
        return M6ShmSnapshot(available: false)
    }

    /// Pure binary parser matching Track 1's 4096-byte little-endian `m6_shm_page_t` ABI byte-for-byte.
    /// Uses acquire memory barriers and a seqlock read loop (max 4 retries per ring entry).
    public static func parse(buffer: UnsafeRawBufferPointer) -> M6ShmSnapshot? {
        guard buffer.count >= pageSize, let base = buffer.baseAddress else { return nil }

        let magic = loadU64(base, offset: 0)
        OSMemoryBarrier()
        guard magic == expectedMagic else { return nil }

        let version = loadU32(base, offset: 8)
        let ringCapacity = loadU32(base, offset: 12)
        guard version == expectedVersion, ringCapacity >= 1, ringCapacity <= maxRingCapacity else { return nil }
        guard ringOffset + Int(ringCapacity) * entryStride <= buffer.count else { return nil }

        let totalStarted = loadU64(base, offset: 16)
        let totalFinished = loadU64(base, offset: 24)
        let totalExecFail = loadU64(base, offset: 32)
        let totalNonZero = loadU64(base, offset: 40)
        let ringWriteSeq = loadU64(base, offset: 48)
        let lastStartUnixNs = loadU64(base, offset: 56)
        let lastFinishUnixNs = loadU64(base, offset: 64)
        let sumDurationUs = loadU64(base, offset: 72)
        let shortRunsLt500ms = loadU64(base, offset: 80)
        let budgetClampedRuns = loadU64(base, offset: 88)
        let generationUnixNs = loadU64(base, offset: 96)
        let ringDropped = loadU64(base, offset: 104)

        var entries: [M6ShmRingEntry] = []
        entries.reserveCapacity(Int(ringCapacity))

        for idx in 0..<Int(ringCapacity) {
            let entryBase = ringOffset + idx * entryStride
            if let entry = readSeqlockEntry(base: base, offset: entryBase) {
                entries.append(entry)
            }
        }

        // M02: Sort chronologically by globalSeq (fallback endUnixNs, then slot seq)
        entries.sort {
            if $0.globalSeq != $1.globalSeq { return $0.globalSeq > $1.globalSeq }
            if $0.endUnixNs != $1.endUnixNs { return $0.endUnixNs > $1.endUnixNs }
            return $0.seq > $1.seq
        }

        return M6ShmSnapshot(
            available: true,
            version: version,
            ringCapacity: ringCapacity,
            totalStarted: totalStarted,
            totalFinished: totalFinished,
            totalExecFail: totalExecFail,
            totalNonZero: totalNonZero,
            ringWriteSeq: ringWriteSeq,
            lastStartUnixNs: lastStartUnixNs,
            lastFinishUnixNs: lastFinishUnixNs,
            sumDurationUs: sumDurationUs,
            shortRunsLt500ms: shortRunsLt500ms,
            budgetClampedRuns: budgetClampedRuns,
            generationUnixNs: generationUnixNs,
            ringDropped: ringDropped,
            recentRuns: entries
        )
    }

    private static func readSeqlockEntry(base: UnsafeRawPointer, offset: Int) -> M6ShmRingEntry? {
        for _ in 0..<4 {
            let s1 = loadU32(base, offset: offset + 0)
            OSMemoryBarrier()
            if s1 == 0 { return nil }
            if (s1 & 1) != 0 { continue }

            let pid = loadI32(base, offset: offset + 4)
            let workers = loadI32(base, offset: offset + 8)
            let recommendedWorkers = loadI32(base, offset: offset + 12)
            let exitCode = loadI32(base, offset: offset + 16)
            let flags = loadU32(base, offset: offset + 20)
            let startUnixNs = loadU64(base, offset: offset + 24)
            let endUnixNs = loadU64(base, offset: offset + 32)
            let durationUs = loadU64(base, offset: offset + 40)
            let load1x100 = loadU32(base, offset: offset + 48)
            let availRamMB = loadU32(base, offset: offset + 52)
            let profile = loadCString(base, offset: offset + 56, maxLength: 24)
            let extBus = loadCString(base, offset: offset + 80, maxLength: 16)
            let globalSeq = loadU64(base, offset: offset + 96)

            OSMemoryBarrier()
            let s2 = loadU32(base, offset: offset + 0)
            if s1 == s2 {
                return M6ShmRingEntry(
                    seq: s1,
                    pid: pid,
                    workers: workers,
                    recommendedWorkers: recommendedWorkers,
                    exitCode: exitCode,
                    flags: flags,
                    startUnixNs: startUnixNs,
                    endUnixNs: endUnixNs,
                    durationUs: durationUs,
                    load1x100: load1x100,
                    availRamMB: availRamMB,
                    profile: profile,
                    extBus: extBus,
                    globalSeq: globalSeq
                )
            }
        }
        return nil
    }

    /// Reads live slot files strictly read-only (`opendir` + `open(O_RDONLY)` + `fstat` + `read` + PID/start-time validation).
    /// Checks external slot directory first; also checks `/tmp/m6-slots` when external is unmounted or fallback slots exist.
    public func readSlots(externalMounted: Bool) -> M6SlotsSnapshot {
        var byPid: [Int32: M6SlotInfo] = [:]
        var usingFallback = false
        if externalMounted {
            for slot in Self.scanSlotDir(externalSlotDir, fromFallbackTmp: false) {
                byPid[slot.pid] = slot
            }
        }
        let fallbackSlots = Self.scanSlotDir(fallbackSlotDir, fromFallbackTmp: true)
        if !fallbackSlots.isEmpty {
            usingFallback = true
            for slot in fallbackSlots where byPid[slot.pid] == nil {
                byPid[slot.pid] = slot
            }
        }
        let deduped = byPid.values.sorted { $0.pid < $1.pid }
        return M6SlotsSnapshot(slots: deduped, usingFallbackTmp: usingFallback)
    }

    /// Pure read-only slot scanner for a single directory (never calls `mkdir`, `unlink`, or `flock`).
    /// M03: validates `S_IFREG` + `st_size > 0`, `bodyPid == filePid`, metadata format, PID start time against
    /// slot timestamp (guarding against PID reuse), and deduplicates by PID.
    public static func scanSlotDir(_ directory: String, fromFallbackTmp: Bool,
                                   isPidAlive: (Int32) -> Bool = M6ShmReader.defaultPidAlive,
                                   procStartSec: (Int32) -> Int64? = M6ShmReader.defaultProcStartSec) -> [M6SlotInfo] {
        guard let dir = opendir(directory) else { return [] }
        defer { closedir(dir) }

        var byPid: [Int32: M6SlotInfo] = [:]
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            guard name.hasPrefix("slot.") else { continue }
            let tail = name.dropFirst(5)
            let pidPart = tail.prefix { $0 != "." }
            guard let filePid = Int32(pidPart), filePid > 0, isPidAlive(filePid) else { continue }
            let suffixProfile: String? = {
                let rest = tail.dropFirst(pidPart.count)
                guard rest.hasPrefix("."), rest.count > 1 else { return nil }
                return String(rest.dropFirst())
            }()

            let path = AppPaths.join(directory, name)
            let fd = open(path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }

            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { continue }

            var buf = [UInt8](repeating: 0, count: 128)
            let n = read(fd, &buf, buf.count - 1)
            guard n > 0 else { continue }

            let text = String(decoding: buf[0..<n], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = text.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 3,
                  let bodyPid = Int32(parts[0]), bodyPid == filePid,
                  let workers = Int(parts[2]), workers > 0 else {
                continue
            }
            let profile = String(parts[1])
            guard !profile.isEmpty else { continue }
            if let suffixProfile, suffixProfile != profile { continue }

            let startEpoch: Int64? = (parts.count >= 4) ? Int64(parts[3]) : nil
            if let epoch = startEpoch, epoch > 0 {
                if let pStart = procStartSec(filePid), pStart > epoch + 2 {
                    // PID was reused after the slot file was written -> ignore stale slot
                    continue
                }
            }

            if byPid[filePid] == nil {
                byPid[filePid] = M6SlotInfo(pid: filePid, profile: profile, workers: workers, fromFallbackTmp: fromFallbackTmp)
            }
        }
        return byPid.values.sorted { $0.pid < $1.pid }
    }

    public static func defaultPidAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    public static func defaultProcStartSec(_ pid: Int32) -> Int64? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard res == size else { return nil }
        return Int64(info.pbi_start_tvsec)
    }

    // MARK: - Little-endian unaligned binary loads

    private static func loadU32(_ base: UnsafeRawPointer, offset: Int) -> UInt32 {
        UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    private static func loadI32(_ base: UnsafeRawPointer, offset: Int) -> Int32 {
        Int32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: Int32.self))
    }

    private static func loadU64(_ base: UnsafeRawPointer, offset: Int) -> UInt64 {
        UInt64(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }

    private static func loadCString(_ base: UnsafeRawPointer, offset: Int, maxLength: Int) -> String {
        let ptr = base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
        let slice = UnsafeBufferPointer(start: ptr, count: maxLength)
        let prefix = slice.prefix { $0 != 0 }
        return String(decoding: prefix, as: UTF8.self)
    }
}
