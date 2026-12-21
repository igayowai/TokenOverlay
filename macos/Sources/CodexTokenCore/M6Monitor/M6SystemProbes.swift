import Darwin
import Foundation
import IOKit

// MARK: - M6VmProbe

/// Samples host VM statistics, corrected available RAM (`free + inactive`, NO `speculative`),
/// kernel memory pressure level, 1-minute load average, and sliding 10-second `Δswapouts`.
public final class M6VmProbe {
    private var lastSwapouts: UInt64?
    private var swapoutHistory: [(at: Date, cumulativePages: UInt64)] = []
    private let windowSeconds: TimeInterval = 10.0

    public init() {}

    public func reset() {
        lastSwapouts = nil
        swapoutHistory.removeAll()
    }

    /// Corrected available RAM in bytes: strictly `(free_count + inactive_count) * pageSize`.
    /// Intentionally excludes `speculative_count` (already accounted inside `free_count` on Darwin).
    public static func correctedAvailableRamBytes(freeCount: UInt64, inactiveCount: UInt64, pageSize: UInt64) -> UInt64 {
        (freeCount &+ inactiveCount) &* pageSize
    }

    /// Records a raw cumulative `vm.swapouts` counter and computes per-tick delta and exact 10s interval growth.
    /// Returns `nil` deltas on the initial baseline call so cumulative historical swap never triggers false alarms.
    /// B09: uses cumulative counter difference against the newest anchor at/before `now - 10s`, so boundary ticks
    /// are never double-counted.
    public func recordSwapouts(cumulativePages: UInt64, pageSize: UInt64, now: Date) -> (deltaPages: UInt64?, deltaBytes: UInt64?, window10sBytes: UInt64?) {
        guard let previous = lastSwapouts else {
            lastSwapouts = cumulativePages
            swapoutHistory = [(now, cumulativePages)]
            return (nil, nil, nil)
        }
        if let lastEntry = swapoutHistory.last, now < lastEntry.at {
            // Clock jumped backwards: re-anchor cleanly
            lastSwapouts = cumulativePages
            swapoutHistory = [(now, cumulativePages)]
            return (nil, nil, nil)
        }
        let deltaPages = cumulativePages >= previous ? cumulativePages - previous : 0
        lastSwapouts = cumulativePages
        let deltaBytes = deltaPages &* pageSize
        swapoutHistory.append((now, cumulativePages))

        let cutoff = now.addingTimeInterval(-windowSeconds)
        if let anchorIdx = swapoutHistory.lastIndex(where: { $0.at <= cutoff }), anchorIdx > 0 {
            swapoutHistory.removeFirst(anchorIdx)
        }
        let anchor = swapoutHistory[0]
        let windowPages = cumulativePages >= anchor.cumulativePages ? cumulativePages - anchor.cumulativePages : 0
        let windowBytes = windowPages &* pageSize
        return (deltaPages, deltaBytes, windowBytes)
    }

    public func sample(now: Date = Date()) -> M6VmSnapshot {
        var cores: Int32 = 12
        var coresSize = MemoryLayout<Int32>.size
        if sysctlbyname("hw.logicalcpu", &cores, &coresSize, nil, 0) != 0 || cores <= 0 {
            cores = Int32(max(1, ProcessInfo.processInfo.activeProcessorCount))
        }

        var memsize: UInt64 = 0
        var memSizeLen = MemoryLayout<UInt64>.size
        let totalRamGiB: Double? = (sysctlbyname("hw.memsize", &memsize, &memSizeLen, nil, 0) == 0 && memsize > 0)
            ? Double(memsize) / 1_073_741_824.0 : nil

        var loads = [Double](repeating: 0, count: 3)
        let load1: Double? = getloadavg(&loads, 3) >= 1 ? loads[0] : nil

        var pressure: Int32 = 0
        var pressureSize = MemoryLayout<Int32>.size
        let pressureLevel: Int? = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pressureSize, nil, 0) == 0
            ? Int(pressure) : nil

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        var vmPageSize: vm_size_t = 16384
        host_page_size(host, &vmPageSize)
        let pageSize = UInt64(vmPageSize > 0 ? vmPageSize : 16384)

        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }

        guard kr == KERN_SUCCESS else {
            // B08: host_statistics64 failure MUST mark VM snapshot unavailable (never fake partial normal)
            return M6VmSnapshot(
                available: false,
                grade: .unobservable,
                logicalCores: Int(cores),
                load1: load1,
                totalRamGiB: totalRamGiB,
                availRamGiB: nil,
                pressureLevel: nil,
                swapoutsDeltaPages: nil,
                swapoutsDeltaBytes: nil,
                swapoutWindow10sBytes: nil,
                pageSize: pageSize,
                timestamp: now
            )
        }

        let availBytes = Self.correctedAvailableRamBytes(
            freeCount: UInt64(vm.free_count),
            inactiveCount: UInt64(vm.inactive_count),
            pageSize: pageSize
        )
        let availRamGiB = Double(availBytes) / 1_073_741_824.0
        let swap = recordSwapouts(cumulativePages: UInt64(vm.swapouts), pageSize: pageSize, now: now)

        return M6VmSnapshot(
            available: true,
            grade: .direct,
            logicalCores: Int(cores),
            load1: load1,
            totalRamGiB: totalRamGiB,
            availRamGiB: availRamGiB,
            pressureLevel: pressureLevel,
            swapoutsDeltaPages: swap.deltaPages,
            swapoutsDeltaBytes: swap.deltaBytes,
            swapoutWindow10sBytes: swap.window10sBytes,
            pageSize: pageSize,
            timestamp: now
        )
    }
}

// MARK: - M6StorageProbe

/// Pure POSIX + IOKit storage probe (zero subprocesses):
/// - Internal `/` headroom (`statvfs`), external `/Volumes/P5 PLUS 2TB` mount & `st_dev`
/// - Dynamic IOKit resolution from APFS volume BSD name → physical whole `IOMedia` → `IOBlockStorageDriver` statistics
///   + `Protocol Characteristics` + `IOUSBHostDevice.UsbLinkSpeed`
/// - Device-change cache invalidation & I/O delta baseline reset
/// - 1-depth non-symlink internal leak tracker on `/private/tmp` and `~/.cache` (`st_dev == rootDev`)
public final class M6StorageProbe {
    public struct ResolvedVolume: Equatable, Sendable {
        public var devID: UInt64
        public var physicalBSD: String?
        public var driverEntryID: UInt64?
        public var transport: M6StorageTransport
        public var linkSpeedGbps: Double?

        public init(devID: UInt64, physicalBSD: String?, driverEntryID: UInt64?,
                    transport: M6StorageTransport, linkSpeedGbps: Double?) {
            self.devID = devID
            self.physicalBSD = physicalBSD
            self.driverEntryID = driverEntryID
            self.transport = transport
            self.linkSpeedGbps = linkSpeedGbps
        }
    }

    public struct RawDiskStats: Equatable, Sendable {
        public var bytesWrite: UInt64
        public var bytesRead: UInt64
        public var opsWrite: UInt64
        public var writeTimeNs: UInt64
        public var errorsWrite: UInt64
        public var retriesWrite: UInt64

        public init(bytesWrite: UInt64 = 0, bytesRead: UInt64 = 0, opsWrite: UInt64 = 0,
                    writeTimeNs: UInt64 = 0, errorsWrite: UInt64 = 0, retriesWrite: UInt64 = 0) {
            self.bytesWrite = bytesWrite
            self.bytesRead = bytesRead
            self.opsWrite = opsWrite
            self.writeTimeNs = writeTimeNs
            self.errorsWrite = errorsWrite
            self.retriesWrite = retriesWrite
        }
    }

    private struct DiskBaseline {
        var stats: RawDiskStats
        var at: Date
    }

    public static let defaultRootPath = "/"
    public static let defaultExternalPath = "/Volumes/P5 PLUS 2TB"

    private let rootPath: String
    private let externalPath: String
    private let leakPaths: [String]
    private let maxLeakEntriesPerDir: Int
    private let volumeResolver: (String, UInt64) -> ResolvedVolume?
    private let driverStatsReader: (UInt64) -> RawDiskStats?

    private var rootCache: ResolvedVolume?
    private var rootBaseline: DiskBaseline?
    private var externalCache: ResolvedVolume?
    private var externalBaseline: DiskBaseline?
    private var lastExternalMounted: Bool?
    private var leakBaselineBytes: UInt64?
    private var lastLeakDeltaMB: Double?
    private var cachedRootDev: UInt64?
    public private(set) var baselineResetCount: Int = 0

    public init(rootPath: String = M6StorageProbe.defaultRootPath,
                externalPath: String = M6StorageProbe.defaultExternalPath,
                leakPaths: [String]? = nil,
                maxLeakEntriesPerDir: Int = 512,
                volumeResolver: @escaping (String, UInt64) -> ResolvedVolume? = M6StorageProbe.resolveVolume,
                driverStatsReader: @escaping (UInt64) -> RawDiskStats? = M6StorageProbe.readDriverStats) {
        self.rootPath = rootPath
        self.externalPath = externalPath
        self.leakPaths = leakPaths ?? ["/private/tmp", AppPaths.join(AppPaths.home, ".cache")]
        self.maxLeakEntriesPerDir = maxLeakEntriesPerDir
        self.volumeResolver = volumeResolver
        self.driverStatsReader = driverStatsReader
    }

    public func reset() {
        rootCache = nil
        rootBaseline = nil
        externalCache = nil
        externalBaseline = nil
        lastExternalMounted = nil
        leakBaselineBytes = nil
        lastLeakDeltaMB = nil
        cachedRootDev = nil
        baselineResetCount = 0
    }

    /// Resets short-term I/O rate baselines after a pause/sleep gap without discarding the startup leak floor.
    public func resetBaselinesOnly() {
        rootBaseline = nil
        externalBaseline = nil
    }

    /// Invalidates cached external IOKit metadata and resets external I/O baseline whenever mount state or `st_dev` changes.
    /// Returns `true` when a baseline reset occurred.
    @discardableResult
    public func syncExternalDeviceState(mounted: Bool, devID: UInt64?) -> Bool {
        var didReset = false
        if !mounted {
            if lastExternalMounted == true || externalCache != nil || externalBaseline != nil {
                externalCache = nil
                externalBaseline = nil
                baselineResetCount += 1
                didReset = true
            }
        } else if let devID {
            if let cached = externalCache, cached.devID != devID {
                externalCache = nil
                externalBaseline = nil
                baselineResetCount += 1
                didReset = true
            } else if lastExternalMounted == false {
                externalCache = nil
                externalBaseline = nil
                baselineResetCount += 1
                didReset = true
            }
        }
        lastExternalMounted = mounted
        return didReset
    }

    /// Testable helper: records raw disk counters and computes delta / rate / latency against baseline.
    public func recordExternalIO(bsdName: String, stats: RawDiskStats, now: Date) -> M6DiskIOSnapshot {
        let result = Self.computeDelta(bsdName: bsdName, current: stats, previous: externalBaseline, now: now)
        externalBaseline = DiskBaseline(stats: stats, at: now)
        return result
    }

    /// Low-frequency (30–60s) 1-depth non-symlink internal leak scan for `/private/tmp` and `~/.cache`.
    /// Never called on fast 2s ticks once initialized.
    @discardableResult
    public func sampleSlowLeak() -> Double? {
        let rootDev: UInt64?
        if let cached = cachedRootDev {
            rootDev = cached
        } else {
            var rootStat = stat()
            rootDev = stat(rootPath, &rootStat) == 0 ? UInt64(bitPattern: Int64(rootStat.st_dev)) : nil
            cachedRootDev = rootDev
        }
        guard let rootDev else {
            lastLeakDeltaMB = nil
            return nil
        }
        let measured = Self.measureInternalLeakBytes(paths: leakPaths, rootDev: rootDev, maxEntriesPerDir: maxLeakEntriesPerDir)
        let currentBytes = measured.bytes
        if !measured.complete {
            // M05: never lower baseline on incomplete scan; if no baseline exists yet, report unverified (nil).
            guard let baseline = leakBaselineBytes else {
                lastLeakDeltaMB = nil
                return nil
            }
            let deltaMB = currentBytes >= baseline ? Double(currentBytes - baseline) / 1_048_576.0 : 0.0
            lastLeakDeltaMB = deltaMB
            return deltaMB
        }
        let deltaMB: Double
        if let baseline = leakBaselineBytes {
            if currentBytes < baseline {
                leakBaselineBytes = currentBytes
                deltaMB = 0.0
            } else {
                deltaMB = Double(currentBytes - baseline) / 1_048_576.0
            }
        } else {
            leakBaselineBytes = currentBytes
            deltaMB = 0.0
        }
        lastLeakDeltaMB = deltaMB
        return deltaMB
    }

    public func sample(now: Date = Date(), includeLeakScan: Bool = false) -> M6StorageSnapshot {
        // 1. Root headroom and device id
        var rootAvailGiB: Double?
        var rootTotalGiB: Double?
        var vfs = statvfs()
        if statvfs(rootPath, &vfs) == 0 && vfs.f_frsize > 0 {
            rootAvailGiB = Double(vfs.f_bavail) * Double(vfs.f_frsize) / 1_073_741_824.0
            rootTotalGiB = Double(vfs.f_blocks) * Double(vfs.f_frsize) / 1_073_741_824.0
        }

        var rootStat = stat()
        let rootDev: UInt64? = stat(rootPath, &rootStat) == 0 ? UInt64(bitPattern: Int64(rootStat.st_dev)) : nil
        cachedRootDev = rootDev

        // Root IOKit resolution & I/O
        if let rootDev {
            if rootCache?.devID != rootDev {
                rootCache = volumeResolver(rootPath, rootDev)
                rootBaseline = nil
            }
        } else {
            rootCache = nil
            rootBaseline = nil
        }

        var rootIO: M6DiskIOSnapshot?
        if let rc = rootCache, let bsd = rc.physicalBSD, let entryID = rc.driverEntryID {
            if let raw = driverStatsReader(entryID) {
                rootIO = Self.computeDelta(bsdName: bsd, current: raw, previous: rootBaseline, now: now)
                rootBaseline = DiskBaseline(stats: raw, at: now)
            } else if let rootDev {
                // M04: driver entryID lookup failed -> invalidate cache, re-resolve, reset baseline
                rootCache = volumeResolver(rootPath, rootDev)
                rootBaseline = nil
                baselineResetCount += 1
                if let rc2 = rootCache, let bsd2 = rc2.physicalBSD, let id2 = rc2.driverEntryID,
                   let raw2 = driverStatsReader(id2) {
                    rootIO = Self.computeDelta(bsdName: bsd2, current: raw2, previous: nil, now: now)
                    rootBaseline = DiskBaseline(stats: raw2, at: now)
                }
            }
        }

        // 2. External volume mount & device id (must be mounted on a distinct st_dev from root)
        var extStat = stat()
        let extStatOk = stat(externalPath, &extStat) == 0 && (extStat.st_mode & S_IFMT) == S_IFDIR
        let rawExtDev: UInt64? = extStatOk ? UInt64(bitPattern: Int64(extStat.st_dev)) : nil
        let externalMounted: Bool
        if let rawExtDev, let rootDev {
            externalMounted = rawExtDev != rootDev
        } else {
            externalMounted = extStatOk
        }
        let externalDevID = externalMounted ? rawExtDev : nil

        syncExternalDeviceState(mounted: externalMounted, devID: externalDevID)

        var externalIO: M6DiskIOSnapshot?
        var externalTransport: M6StorageTransport = externalMounted ? .unknown : .unmounted
        var externalLinkSpeedGbps: Double?
        var externalPhysicalBSD: String?

        if externalMounted, let externalDevID {
            if externalCache == nil {
                externalCache = volumeResolver(externalPath, externalDevID)
            }
            if let ec = externalCache {
                if let bsd = ec.physicalBSD, let entryID = ec.driverEntryID {
                    if let raw = driverStatsReader(entryID) {
                        externalIO = recordExternalIO(bsdName: bsd, stats: raw, now: now)
                    } else {
                        // M04: cached entryID disappeared (e.g., unplug/replug reused st_dev) -> invalidate & re-resolve
                        externalCache = volumeResolver(externalPath, externalDevID)
                        externalBaseline = nil
                        baselineResetCount += 1
                        if let ec2 = externalCache, let bsd2 = ec2.physicalBSD, let id2 = ec2.driverEntryID,
                           let raw2 = driverStatsReader(id2) {
                            externalIO = recordExternalIO(bsdName: bsd2, stats: raw2, now: now)
                        }
                    }
                }
                if let ecFinal = externalCache {
                    externalPhysicalBSD = ecFinal.physicalBSD
                    externalTransport = ecFinal.transport
                    externalLinkSpeedGbps = ecFinal.linkSpeedGbps
                }
            }
        }

        // 3. 1-depth non-symlink internal leak tracker on rootDev (slow-tick or initial baseline only)
        let leakDeltaMB: Double?
        if includeLeakScan || leakBaselineBytes == nil {
            leakDeltaMB = sampleSlowLeak()
        } else {
            leakDeltaMB = lastLeakDeltaMB
        }

        return M6StorageSnapshot(
            rootAvailGiB: rootAvailGiB,
            rootTotalGiB: rootTotalGiB,
            rootPhysicalBSD: rootCache?.physicalBSD,
            rootIO: rootIO,
            externalMounted: externalMounted,
            externalDevID: externalDevID,
            externalPhysicalBSD: externalPhysicalBSD,
            externalTransport: externalTransport,
            externalLinkSpeedGbps: externalLinkSpeedGbps,
            externalIO: externalIO,
            internalLeakDeltaMB: leakDeltaMB,
            baselineResetCount: baselineResetCount,
            timestamp: now
        )
    }

    // MARK: - 1-depth non-symlink internal leak measurement

    private struct LeakFileID: Hashable {
        let dev: UInt64
        let ino: UInt64
    }

    public static func measureInternalLeakBytes(paths: [String], rootDev: UInt64, maxEntriesPerDir: Int = 512) -> (bytes: UInt64, complete: Bool) {
        var total: UInt64 = 0
        var complete = true
        var seenInodes: Set<LeakFileID> = []
        for root in paths {
            var dirStat = stat()
            if lstat(root, &dirStat) != 0 {
                if errno == EACCES || errno == EPERM { complete = false }
                continue
            }
            // Skip if the directory itself is a symlink (e.g. ~/.cache symlinked to external SSD)
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else { continue }
            guard UInt64(bitPattern: Int64(dirStat.st_dev)) == rootDev else { continue }
            let sub = scanNonSymlinkFiles(directory: root, rootDev: rootDev, remainingDepth: 1,
                                          maxEntries: maxEntriesPerDir, seenInodes: &seenInodes)
            total &+= sub.bytes
            if !sub.complete { complete = false }
        }
        return (total, complete)
    }

    private static func scanNonSymlinkFiles(directory: String, rootDev: UInt64, remainingDepth: Int, maxEntries: Int,
                                            seenInodes: inout Set<LeakFileID>) -> (bytes: UInt64, complete: Bool) {
        guard let dir = opendir(directory) else {
            let err = errno
            return (0, !(err == EACCES || err == EPERM))
        }
        defer { closedir(dir) }
        var total: UInt64 = 0
        var complete = true
        var count = 0
        while let ent = readdir(dir) {
            let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if count >= maxEntries {
                complete = false
                break
            }
            count += 1
            let path = AppPaths.join(directory, name)
            var st = stat()
            if lstat(path, &st) != 0 {
                if errno == EACCES || errno == EPERM { complete = false }
                continue
            }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK { continue }
            let fileDev = UInt64(bitPattern: Int64(st.st_dev))
            guard fileDev == rootDev else { continue }
            if kind == S_IFREG {
                let fid = LeakFileID(dev: fileDev, ino: UInt64(st.st_ino))
                if seenInodes.insert(fid).inserted {
                    // M05: actual allocated disk bytes (st_blocks * 512), deduplicated across hardlinks
                    total &+= UInt64(max(0, st.st_blocks)) &* 512
                }
            } else if kind == S_IFDIR && remainingDepth > 0 {
                let sub = scanNonSymlinkFiles(directory: path, rootDev: rootDev, remainingDepth: remainingDepth - 1,
                                              maxEntries: min(128, maxEntries), seenInodes: &seenInodes)
                total &+= sub.bytes
                if !sub.complete { complete = false }
            }
        }
        return (total, complete)
    }

    // MARK: - Dynamic IOKit Chain

    public static func bsdNameForMount(_ path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        let raw = withUnsafePointer(to: &fs.f_mntfromname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) { String(cString: $0) }
        }
        guard raw.hasPrefix("/dev/") else { return nil }
        let stripped = String(raw.dropFirst(5))
        return stripped.isEmpty ? nil : stripped
    }

    public static func resolveVolume(path: String, devID: UInt64) -> ResolvedVolume? {
        guard let bsd = bsdNameForMount(path) else { return nil }
        return resolveBSD(bsd, devID: devID)
    }

    public static func resolveBSD(_ bsdName: String, devID: UInt64 = 0) -> ResolvedVolume? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
        let rootService = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard rootService != IO_OBJECT_NULL else { return nil }

        var physicalBSD: String?
        var driverEntryID: UInt64?
        var transport: M6StorageTransport = .unknown
        var usbLinkSpeedGbps: Double?
        var pcieLinkSpeedGbps: Double?

        var queue: [io_registry_entry_t] = [rootService]
        var visited: Set<UInt64> = []
        var idx = 0

        defer {
            for entry in queue {
                IOObjectRelease(entry)
            }
        }

        while idx < queue.count && visited.count < 256 {
            let entry = queue[idx]
            idx += 1

            var entryID: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS {
                if !visited.insert(entryID).inserted { continue }
            }

            var classNameBuf = [CChar](repeating: 0, count: 128)
            let className: String
            if IOObjectGetClass(entry, &classNameBuf) == KERN_SUCCESS {
                className = String(cString: classNameBuf)
            } else {
                className = ""
            }

            // Physical whole IOMedia (exact class "IOMedia", skipping synthesized "AppleAPFSMedia")
            if physicalBSD == nil && className == "IOMedia" {
                if let wholeRef = IORegistryEntryCreateCFProperty(entry, "Whole" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                   let isWhole = wholeRef as? Bool, isWhole,
                   let bsdRef = IORegistryEntryCreateCFProperty(entry, "BSD Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                   let bsd = bsdRef as? String, !bsd.isEmpty {
                    physicalBSD = bsd
                }
            }

            // IOBlockStorageDriver statistics source (prefer the driver directly above physical IOMedia)
            if driverEntryID == nil && IOObjectConformsTo(entry, "IOBlockStorageDriver") != 0 {
                if entryID != 0 {
                    driverEntryID = entryID
                }
            }

            // Protocol Characteristics -> Physical Interconnect
            if transport == .unknown,
               let protoRef = IORegistryEntryCreateCFProperty(entry, "Protocol Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
               let proto = protoRef as? [String: Any],
               let interconnect = proto["Physical Interconnect"] as? String {
                let lower = interconnect.lowercased()
                if lower.contains("usb") {
                    transport = .usb
                } else if lower.contains("pci") || lower.contains("thunderbolt") || lower.contains("nvme") || lower.contains("apple fabric") {
                    transport = .thunderboltPCIe
                }
            }

            // USB negotiated link speed from ancestor IOUSBHostDevice
            if usbLinkSpeedGbps == nil && IOObjectConformsTo(entry, "IOUSBHostDevice") != 0 {
                if let speedRef = IORegistryEntryCreateCFProperty(entry, "UsbLinkSpeed" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                   let num = speedRef as? NSNumber {
                    let bps = num.doubleValue
                    if bps > 0 {
                        usbLinkSpeedGbps = bps / 1_000_000_000.0
                    }
                }
            }

            // PCIe/Thunderbolt numeric link speed ONLY if directly reported in IOKit
            if pcieLinkSpeedGbps == nil && (className.contains("Thunderbolt") || className.contains("IOPCIDevice")) {
                for key in ["Current Link Speed", "Link Speed"] {
                    if let speedRef = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                       let num = speedRef as? NSNumber {
                        let val = num.doubleValue
                        if val >= 40_000_000_000 {
                            pcieLinkSpeedGbps = val / 1_000_000_000.0
                            break
                        }
                    }
                }
            }

            var parentIter: io_iterator_t = IO_OBJECT_NULL
            if IORegistryEntryGetParentIterator(entry, kIOServicePlane, &parentIter) == KERN_SUCCESS {
                defer { IOObjectRelease(parentIter) }
                while true {
                    let parent = IOIteratorNext(parentIter)
                    if parent == IO_OBJECT_NULL { break }
                    queue.append(parent)
                }
            }
        }

        let resolvedSpeed: Double? = (transport == .usb) ? usbLinkSpeedGbps : pcieLinkSpeedGbps
        return ResolvedVolume(
            devID: devID,
            physicalBSD: physicalBSD,
            driverEntryID: driverEntryID,
            transport: transport,
            linkSpeedGbps: resolvedSpeed
        )
    }

    public static func readDriverStats(entryID: UInt64) -> RawDiskStats? {
        guard let matching = IORegistryEntryIDMatching(entryID) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        guard let statsRef = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let dict = statsRef as? [String: Any] else { return nil }

        func u64(_ key: String) -> UInt64 {
            (dict[key] as? NSNumber)?.uint64Value ?? 0
        }

        return RawDiskStats(
            bytesWrite: u64("Bytes (Write)"),
            bytesRead: u64("Bytes (Read)"),
            opsWrite: u64("Operations (Write)"),
            writeTimeNs: u64("Total Time (Write)"),
            errorsWrite: u64("Errors (Write)"),
            retriesWrite: u64("Retries (Write)")
        )
    }

    private static func computeDelta(bsdName: String, current: RawDiskStats, previous: DiskBaseline?, now: Date) -> M6DiskIOSnapshot {
        guard let prev = previous else {
            return M6DiskIOSnapshot(bsdName: bsdName, grade: .direct)
        }
        let elapsed = now.timeIntervalSince(prev.at)
        let bw = current.bytesWrite >= prev.stats.bytesWrite ? current.bytesWrite - prev.stats.bytesWrite : 0
        let br = current.bytesRead >= prev.stats.bytesRead ? current.bytesRead - prev.stats.bytesRead : 0
        let ops = current.opsWrite >= prev.stats.opsWrite ? current.opsWrite - prev.stats.opsWrite : 0
        let wtime = current.writeTimeNs >= prev.stats.writeTimeNs ? current.writeTimeNs - prev.stats.writeTimeNs : 0
        let errs = current.errorsWrite >= prev.stats.errorsWrite ? current.errorsWrite - prev.stats.errorsWrite : 0
        let retries = current.retriesWrite >= prev.stats.retriesWrite ? current.retriesWrite - prev.stats.retriesWrite : 0

        let mbPerSec: Double? = elapsed > 0.05 ? (Double(bw) / 1_048_576.0) / elapsed : nil
        let avgLatMs: Double? = ops > 0 ? (Double(wtime) / Double(ops)) / 1_000_000.0 : nil

        return M6DiskIOSnapshot(
            bsdName: bsdName,
            bytesWriteDelta: bw,
            bytesReadDelta: br,
            opsWriteDelta: ops,
            writeTimeNsDelta: wtime,
            errorsWriteDelta: errs,
            retriesWriteDelta: retries,
            writeMBPerSec: mbPerSec,
            avgWriteLatencyMs: avgLatMs,
            grade: .direct
        )
    }
}

// MARK: - M6SccacheProbe

/// Verifies `~/.cargo/config.toml` external target-dir and `sccache` setup without ever spawning `sccache`.
public final class M6SccacheProbe {
    public static let defaultConfigPath = AppPaths.join(AppPaths.home, ".cargo", "config.toml")
    public static let expectedExternalPrefix = "/Volumes/P5 PLUS 2TB"

    private let configPath: String
    private let externalPrefix: String
    private var lastStamp: AppFileStamp?
    private var cached = M6SccacheSnapshot()

    public init(configPath: String = M6SccacheProbe.defaultConfigPath,
                externalPrefix: String = M6SccacheProbe.expectedExternalPrefix) {
        self.configPath = configPath
        self.externalPrefix = externalPrefix
    }

    public func sample(daemonRunning: Bool) -> M6SccacheSnapshot {
        guard let stamp = AppFileStamp.of(configPath) else {
            lastStamp = nil
            cached = M6SccacheSnapshot(configExists: false, daemonRunning: daemonRunning)
            return cached
        }
        if lastStamp != stamp {
            lastStamp = stamp
            if let text = try? String(contentsOfFile: configPath, encoding: .utf8) {
                cached = Self.parseCargoConfig(text, externalPrefix: externalPrefix, daemonRunning: daemonRunning)
            } else {
                cached = M6SccacheSnapshot(configExists: false, daemonRunning: daemonRunning)
            }
        }
        var copy = cached
        copy.daemonRunning = daemonRunning
        return copy
    }

    public static func parseCargoConfig(_ text: String, externalPrefix: String = expectedExternalPrefix,
                                        daemonRunning: Bool = false) -> M6SccacheSnapshot {
        var section = ""
        var targetDir: String?
        var rustcWrapper: String?
        var sccacheDir: String?

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let stripped = stripTomlComment(String(rawLine)).trimmingCharacters(in: .whitespaces)
            if stripped.isEmpty { continue }
            if stripped.hasPrefix("[") && stripped.hasSuffix("]") {
                section = String(stripped.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
                continue
            }
            guard let eq = stripped.firstIndex(of: "=") else { continue }
            let key = stripped[..<eq].trimmingCharacters(in: .whitespaces)
            let val = unquoteTomlValue(String(stripped[stripped.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
            guard !val.isEmpty else { continue }
            if section == "build" || section.isEmpty {
                if key == "target-dir" { targetDir = val }
                else if key == "rustc-wrapper" { rustcWrapper = val }
            }
            if section == "env" {
                if key == "SCCACHE_DIR" { sccacheDir = val }
            }
        }

        let targetValid = isUnderExternalPrefix(targetDir, externalPrefix: externalPrefix)
        let wrapperValid: Bool = rustcWrapper.map {
            URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "sccache"
        } ?? false
        let sccacheValid = isUnderExternalPrefix(sccacheDir, externalPrefix: externalPrefix)

        return M6SccacheSnapshot(
            configExists: true,
            targetDir: targetDir,
            targetDirExternalValid: targetValid,
            rustcWrapper: rustcWrapper,
            sccacheConfigured: wrapperValid,
            sccacheDir: sccacheDir,
            sccacheDirExternalValid: sccacheValid,
            daemonRunning: daemonRunning
        )
    }

    /// M10: Canonicalizes `..` segments and verifies exact path component boundary against `externalPrefix`.
    public static func isUnderExternalPrefix(_ rawPath: String?, externalPrefix: String = expectedExternalPrefix) -> Bool {
        guard let raw = rawPath, !raw.isEmpty else { return false }
        let normPrefix = normalizePath(externalPrefix)
        let normPath = normalizePath(raw)
        return normPath == normPrefix || normPath.hasPrefix(normPrefix + "/")
    }

    private static func normalizePath(_ path: String) -> String {
        let expanded: String
        if path == "~" {
            expanded = AppPaths.home
        } else if path.hasPrefix("~/") {
            expanded = AppPaths.join(AppPaths.home, String(path.dropFirst(2)))
        } else {
            expanded = path
        }
        let std = URL(fileURLWithPath: expanded).standardizedFileURL.path
        if std.count > 1 && std.hasSuffix("/") {
            return String(std.dropLast())
        }
        return std
    }

    private static func stripTomlComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        for idx in line.indices {
            let ch = line[idx]
            if escaped { escaped = false; continue }
            if ch == "\\" && inDouble { escaped = true; continue }
            if ch == "\"" && !inSingle { inDouble.toggle(); continue }
            if ch == "'" && !inDouble { inSingle.toggle(); continue }
            if ch == "#" && !inDouble && !inSingle {
                return String(line[..<idx])
            }
        }
        return line
    }

    private static func unquoteTomlValue(_ value: String) -> String {
        if value.count >= 2 && ((value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'"))) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
