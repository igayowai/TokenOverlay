import Foundation

/// Epistemic reliability grade for each M6 Local Compute Monitor signal.
/// Unverified or missing signals must never be presented as "정상".
public enum M6EpistemicGrade: String, Equatable, Sendable {
    case direct
    case verifiedDerived
    case estimatedReference
    case unobservable
}

/// Severity state of the M6 monitor, ordered from calmest to most urgent.
public enum M6Severity: Int, Comparable, Equatable, Sendable {
    case normal = 0
    case active = 1
    case unknown = 2
    case warning = 3
    case critical = 4

    public static func < (lhs: M6Severity, rhs: M6Severity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var symbol: String {
        switch self {
        case .normal: return "●"
        case .active: return "◆"
        case .unknown: return "?"
        case .warning: return "▲"
        case .critical: return "■"
        }
    }
}

/// Physical transport detected for the external SSD (`/Volumes/P5 PLUS 2TB`).
public enum M6StorageTransport: String, Equatable, Sendable {
    case usb
    case thunderboltPCIe
    case unmounted
    case unknown
}

/// One ring entry decoded from the Track 1 POSIX shared-memory block (`/m6_mon_v1`).
public struct M6ShmRingEntry: Equatable, Sendable {
    public var seq: UInt32
    public var pid: Int32
    public var workers: Int32
    public var recommendedWorkers: Int32
    public var exitCode: Int32
    public var flags: UInt32
    public var startUnixNs: UInt64
    public var endUnixNs: UInt64
    public var durationUs: UInt64
    public var load1x100: UInt32
    public var availRamMB: UInt32
    public var profile: String
    public var extBus: String
    public var globalSeq: UInt64

    public init(seq: UInt32 = 0, pid: Int32 = 0, workers: Int32 = 0, recommendedWorkers: Int32 = 0,
                exitCode: Int32 = 0, flags: UInt32 = 0, startUnixNs: UInt64 = 0, endUnixNs: UInt64 = 0,
                durationUs: UInt64 = 0, load1x100: UInt32 = 0, availRamMB: UInt32 = 0,
                profile: String = "", extBus: String = "", globalSeq: UInt64 = 0) {
        self.seq = seq
        self.pid = pid
        self.workers = workers
        self.recommendedWorkers = recommendedWorkers
        self.exitCode = exitCode
        self.flags = flags
        self.startUnixNs = startUnixNs
        self.endUnixNs = endUnixNs
        self.durationUs = durationUs
        self.load1x100 = load1x100
        self.availRamMB = availRamMB
        self.profile = profile
        self.extBus = extBus
        self.globalSeq = globalSeq
    }
}

/// Snapshot decoded from `/m6_mon_v1` (Track 1 binary ABI, 4096 bytes).
public struct M6ShmSnapshot: Equatable, Sendable {
    public var available: Bool
    public var version: UInt32
    public var ringCapacity: UInt32
    public var totalStarted: UInt64
    public var totalFinished: UInt64
    public var totalExecFail: UInt64
    public var totalNonZero: UInt64
    public var ringWriteSeq: UInt64
    public var lastStartUnixNs: UInt64
    public var lastFinishUnixNs: UInt64
    public var sumDurationUs: UInt64
    public var shortRunsLt500ms: UInt64
    public var budgetClampedRuns: UInt64
    public var generationUnixNs: UInt64
    public var ringDropped: UInt64
    public var recentRuns: [M6ShmRingEntry]

    public init(available: Bool = false, version: UInt32 = 0, ringCapacity: UInt32 = 0,
                totalStarted: UInt64 = 0, totalFinished: UInt64 = 0, totalExecFail: UInt64 = 0,
                totalNonZero: UInt64 = 0, ringWriteSeq: UInt64 = 0, lastStartUnixNs: UInt64 = 0,
                lastFinishUnixNs: UInt64 = 0, sumDurationUs: UInt64 = 0, shortRunsLt500ms: UInt64 = 0,
                budgetClampedRuns: UInt64 = 0, generationUnixNs: UInt64 = 0, ringDropped: UInt64 = 0,
                recentRuns: [M6ShmRingEntry] = []) {
        self.available = available
        self.version = version
        self.ringCapacity = ringCapacity
        self.totalStarted = totalStarted
        self.totalFinished = totalFinished
        self.totalExecFail = totalExecFail
        self.totalNonZero = totalNonZero
        self.ringWriteSeq = ringWriteSeq
        self.lastStartUnixNs = lastStartUnixNs
        self.lastFinishUnixNs = lastFinishUnixNs
        self.sumDurationUs = sumDurationUs
        self.shortRunsLt500ms = shortRunsLt500ms
        self.budgetClampedRuns = budgetClampedRuns
        self.generationUnixNs = generationUnixNs
        self.ringDropped = ringDropped
        self.recentRuns = recentRuns
    }
}

/// One live slot file read strictly read-only from `m6-slots/slot.<pid>`.
public struct M6SlotInfo: Equatable, Sendable {
    public var pid: Int32
    public var profile: String
    public var workers: Int
    public var fromFallbackTmp: Bool

    public init(pid: Int32, profile: String, workers: Int, fromFallbackTmp: Bool = false) {
        self.pid = pid
        self.profile = profile
        self.workers = workers
        self.fromFallbackTmp = fromFallbackTmp
    }
}

/// Aggregated live slot reservations.
public struct M6SlotsSnapshot: Equatable, Sendable {
    public var slots: [M6SlotInfo]
    public var usingFallbackTmp: Bool

    public init(slots: [M6SlotInfo] = [], usingFallbackTmp: Bool = false) {
        self.slots = slots
        self.usingFallbackTmp = usingFallbackTmp
    }

    public var activeSlots: Int { slots.count }
    public var reservedWorkers: Int { slots.reduce(0) { $0 + $1.workers } }

    public var uniqueProfiles: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for slot in slots where !slot.profile.isEmpty && seen.insert(slot.profile).inserted {
            result.append(slot.profile)
        }
        return result
    }
}

/// Host VM / memory pressure / load reading (`M6VmProbe`).
public struct M6VmSnapshot: Equatable, Sendable {
    public var available: Bool
    public var grade: M6EpistemicGrade
    public var logicalCores: Int
    public var load1: Double?
    public var totalRamGiB: Double?
    /// Corrected available RAM: `(free_count + inactive_count) * pageSize` (no `speculative_count` double-count).
    public var availRamGiB: Double?
    /// `kern.memorystatus_vm_pressure_level` (1=normal, 2=warn, 4=critical).
    public var pressureLevel: Int?
    /// Delta of `vm.swapouts` pages since previous tick (`nil` on initial baseline tick).
    public var swapoutsDeltaPages: UInt64?
    /// Delta of `vm.swapouts` bytes since previous tick (`nil` on initial baseline tick).
    public var swapoutsDeltaBytes: UInt64?
    /// Sliding 10-second cumulative `Δswapouts` bytes (`nil` on initial baseline tick).
    public var swapoutWindow10sBytes: UInt64?
    public var pageSize: UInt64
    public var timestamp: Date

    public init(available: Bool = false, grade: M6EpistemicGrade = .unobservable, logicalCores: Int = 12,
                load1: Double? = nil, totalRamGiB: Double? = nil, availRamGiB: Double? = nil,
                pressureLevel: Int? = nil, swapoutsDeltaPages: UInt64? = nil, swapoutsDeltaBytes: UInt64? = nil,
                swapoutWindow10sBytes: UInt64? = nil, pageSize: UInt64 = 16384, timestamp: Date = Date()) {
        self.available = available
        self.grade = grade
        self.logicalCores = logicalCores
        self.load1 = load1
        self.totalRamGiB = totalRamGiB
        self.availRamGiB = availRamGiB
        self.pressureLevel = pressureLevel
        self.swapoutsDeltaPages = swapoutsDeltaPages
        self.swapoutsDeltaBytes = swapoutsDeltaBytes
        self.swapoutWindow10sBytes = swapoutWindow10sBytes
        self.pageSize = pageSize
        self.timestamp = timestamp
    }
}

/// Physical disk I/O delta read directly from IOKit `IOBlockStorageDriver` statistics.
public struct M6DiskIOSnapshot: Equatable, Sendable {
    public var bsdName: String
    public var bytesWriteDelta: UInt64?
    public var bytesReadDelta: UInt64?
    public var opsWriteDelta: UInt64?
    public var writeTimeNsDelta: UInt64?
    public var errorsWriteDelta: UInt64?
    public var retriesWriteDelta: UInt64?
    public var writeMBPerSec: Double?
    public var avgWriteLatencyMs: Double?
    public var grade: M6EpistemicGrade

    public init(bsdName: String, bytesWriteDelta: UInt64? = nil, bytesReadDelta: UInt64? = nil,
                opsWriteDelta: UInt64? = nil, writeTimeNsDelta: UInt64? = nil, errorsWriteDelta: UInt64? = nil,
                retriesWriteDelta: UInt64? = nil, writeMBPerSec: Double? = nil, avgWriteLatencyMs: Double? = nil,
                grade: M6EpistemicGrade = .direct) {
        self.bsdName = bsdName
        self.bytesWriteDelta = bytesWriteDelta
        self.bytesReadDelta = bytesReadDelta
        self.opsWriteDelta = opsWriteDelta
        self.writeTimeNsDelta = writeTimeNsDelta
        self.errorsWriteDelta = errorsWriteDelta
        self.retriesWriteDelta = retriesWriteDelta
        self.writeMBPerSec = writeMBPerSec
        self.avgWriteLatencyMs = avgWriteLatencyMs
        self.grade = grade
    }
}

/// Storage headroom, external bus transport, physical disk I/O, and 1-depth internal leak reading (`M6StorageProbe`).
public struct M6StorageSnapshot: Equatable, Sendable {
    public var rootAvailGiB: Double?
    public var rootTotalGiB: Double?
    public var rootPhysicalBSD: String?
    public var rootIO: M6DiskIOSnapshot?
    public var externalMounted: Bool
    public var externalDevID: UInt64?
    public var externalPhysicalBSD: String?
    public var externalTransport: M6StorageTransport
    /// Negotiated link speed in Gbps, ONLY populated when directly read numerically from IOKit.
    public var externalLinkSpeedGbps: Double?
    public var externalIO: M6DiskIOSnapshot?
    /// 1-depth non-symlink growth on root filesystem under `/private/tmp` + `~/.cache` above startup baseline (MiB).
    public var internalLeakDeltaMB: Double?
    public var baselineResetCount: Int
    public var timestamp: Date

    public init(rootAvailGiB: Double? = nil, rootTotalGiB: Double? = nil, rootPhysicalBSD: String? = nil,
                rootIO: M6DiskIOSnapshot? = nil, externalMounted: Bool = false, externalDevID: UInt64? = nil,
                externalPhysicalBSD: String? = nil, externalTransport: M6StorageTransport = .unknown,
                externalLinkSpeedGbps: Double? = nil, externalIO: M6DiskIOSnapshot? = nil,
                internalLeakDeltaMB: Double? = nil, baselineResetCount: Int = 0, timestamp: Date = Date()) {
        self.rootAvailGiB = rootAvailGiB
        self.rootTotalGiB = rootTotalGiB
        self.rootPhysicalBSD = rootPhysicalBSD
        self.rootIO = rootIO
        self.externalMounted = externalMounted
        self.externalDevID = externalDevID
        self.externalPhysicalBSD = externalPhysicalBSD
        self.externalTransport = externalTransport
        self.externalLinkSpeedGbps = externalLinkSpeedGbps
        self.externalIO = externalIO
        self.internalLeakDeltaMB = internalLeakDeltaMB
        self.baselineResetCount = baselineResetCount
        self.timestamp = timestamp
    }
}

/// 1-hour sliding window audit summary from `paseo.db` (never retains raw commands or secrets).
public struct M6PaseoAuditSnapshot: Equatable, Sendable {
    public var available: Bool
    public var grade: M6EpistemicGrade
    public var windowSeconds: TimeInterval
    public var shellCommands1h: Int
    public var m6CoordinatorCalls1h: Int
    public var grepRegressions1h: Int
    public var findRegressions1h: Int
    public var fixedJ12Regressions1h: Int
    public var internalTmpLeaks1h: Int
    public var repeatReads1h: Int
    public var largeOutputs1h: Int
    public var scannedScopes: Int
    public var dbReadDurationMs: Double
    public var updatedAt: Date

    public var totalRegressions1h: Int {
        grepRegressions1h + findRegressions1h + fixedJ12Regressions1h + internalTmpLeaks1h
    }

    public init(available: Bool = false, grade: M6EpistemicGrade = .unobservable, windowSeconds: TimeInterval = 3600,
                shellCommands1h: Int = 0, m6CoordinatorCalls1h: Int = 0, grepRegressions1h: Int = 0,
                findRegressions1h: Int = 0, fixedJ12Regressions1h: Int = 0, internalTmpLeaks1h: Int = 0,
                repeatReads1h: Int = 0, largeOutputs1h: Int = 0, scannedScopes: Int = 0,
                dbReadDurationMs: Double = 0, updatedAt: Date = Date()) {
        self.available = available
        self.grade = grade
        self.windowSeconds = windowSeconds
        self.shellCommands1h = shellCommands1h
        self.m6CoordinatorCalls1h = m6CoordinatorCalls1h
        self.grepRegressions1h = grepRegressions1h
        self.findRegressions1h = findRegressions1h
        self.fixedJ12Regressions1h = fixedJ12Regressions1h
        self.internalTmpLeaks1h = internalTmpLeaks1h
        self.repeatReads1h = repeatReads1h
        self.largeOutputs1h = largeOutputs1h
        self.scannedScopes = scannedScopes
        self.dbReadDurationMs = dbReadDurationMs
        self.updatedAt = updatedAt
    }
}

/// Cargo / sccache external build cache verification (`M6SccacheProbe`).
public struct M6SccacheSnapshot: Equatable, Sendable {
    public var configExists: Bool
    public var targetDir: String?
    public var targetDirExternalValid: Bool
    public var rustcWrapper: String?
    public var sccacheConfigured: Bool
    public var sccacheDir: String?
    public var sccacheDirExternalValid: Bool
    public var daemonRunning: Bool

    public var configValid: Bool {
        configExists && targetDirExternalValid && sccacheConfigured && sccacheDirExternalValid
    }

    public init(configExists: Bool = false, targetDir: String? = nil, targetDirExternalValid: Bool = false,
                rustcWrapper: String? = nil, sccacheConfigured: Bool = false, sccacheDir: String? = nil,
                sccacheDirExternalValid: Bool = false, daemonRunning: Bool = false) {
        self.configExists = configExists
        self.targetDir = targetDir
        self.targetDirExternalValid = targetDirExternalValid
        self.rustcWrapper = rustcWrapper
        self.sccacheConfigured = sccacheConfigured
        self.sccacheDir = sccacheDir
        self.sccacheDirExternalValid = sccacheDirExternalValid
        self.daemonRunning = daemonRunning
    }
}

/// Per-process `RUSAGE_INFO_V6` QoS & reference telemetry collected on the `KERN_PROC_ALL` pass.
public struct M6ProcessQoSSnapshot: Equatable, Sendable {
    public var available: Bool
    public var grade: M6EpistemicGrade
    public var activeWorkerCount: Int
    public var totalActiveCpuNs: UInt64
    public var bgCpuNs: UInt64
    public var utilityCpuNs: UInt64
    public var bgShare: Double
    public var utilityShare: Double
    public var maxWorkerBgShare: Double
    public var maxWorkerUtilityShare: Double
    /// Reference signal (`Δri_user_ptime`).
    public var ptimeNs: UInt64
    /// Reference signal (`Δri_runnable_time`, clamped signed diff).
    public var runnableTimeNs: UInt64
    public var pageWaitTimeNs: UInt64
    public var agentSubtreeLogicalWriteBytes: UInt64
    public var sccacheRunning: Bool
    public var windowSeconds: Double
    public var timestamp: Date

    public init(available: Bool = false, grade: M6EpistemicGrade = .unobservable, activeWorkerCount: Int = 0,
                totalActiveCpuNs: UInt64 = 0, bgCpuNs: UInt64 = 0, utilityCpuNs: UInt64 = 0,
                bgShare: Double = 0, utilityShare: Double = 0, maxWorkerBgShare: Double = 0,
                maxWorkerUtilityShare: Double = 0, ptimeNs: UInt64 = 0, runnableTimeNs: UInt64 = 0,
                pageWaitTimeNs: UInt64 = 0, agentSubtreeLogicalWriteBytes: UInt64 = 0,
                sccacheRunning: Bool = false, windowSeconds: Double = 0, timestamp: Date = Date()) {
        self.available = available
        self.grade = grade
        self.activeWorkerCount = activeWorkerCount
        self.totalActiveCpuNs = totalActiveCpuNs
        self.bgCpuNs = bgCpuNs
        self.utilityCpuNs = utilityCpuNs
        self.bgShare = bgShare
        self.utilityShare = utilityShare
        self.maxWorkerBgShare = maxWorkerBgShare
        self.maxWorkerUtilityShare = maxWorkerUtilityShare
        self.ptimeNs = ptimeNs
        self.runnableTimeNs = runnableTimeNs
        self.pageWaitTimeNs = pageWaitTimeNs
        self.agentSubtreeLogicalWriteBytes = agentSubtreeLogicalWriteBytes
        self.sccacheRunning = sccacheRunning
        self.windowSeconds = windowSeconds
        self.timestamp = timestamp
    }
}

/// Rendered M6 Local Compute Monitor snapshot delivered to the overlay capsule and Ctrl list.
public struct M6MonitorSnapshot: Equatable, Sendable {
    public var severity: M6Severity
    public var symbol: String
    public var row1Left: String
    public var row1Right: String
    public var row1RightAlert: Bool
    public var row2Left: String
    public var row2LeftAlert: Bool
    public var row2Right: String
    public var row2RightAlert: Bool
    /// Live 1-minute load average for the Row 1 right visual load gauge (`nil` when VM unavailable).
    public var load1: Double?
    /// Logical core saturation mark (100% tick on the load gauge, e.g., 12 on Apple M6).
    public var logicalCores: Int
    /// Semantic severity of the load gauge independent of unrelated SSD/audit faults.
    public var loadSeverity: M6Severity
    /// Semantic severity of internal SSD headroom/leak independent of unrelated CPU/audit faults.
    public var ssdSeverity: M6Severity
    public var listDetailLines: [String]
    public var activeFaults: [String]
    public var updatedAt: Date

    public init(severity: M6Severity, symbol: String, row1Left: String, row1Right: String,
                row1RightAlert: Bool = false, row2Left: String, row2LeftAlert: Bool = false,
                row2Right: String, row2RightAlert: Bool = false,
                load1: Double? = nil, logicalCores: Int = 12, loadSeverity: M6Severity = .normal,
                ssdSeverity: M6Severity = .normal,
                listDetailLines: [String] = [],
                activeFaults: [String] = [], updatedAt: Date = Date()) {
        self.severity = severity
        self.symbol = symbol
        self.row1Left = row1Left
        self.row1Right = row1Right
        self.row1RightAlert = row1RightAlert
        self.row2Left = row2Left
        self.row2LeftAlert = row2LeftAlert
        self.row2Right = row2Right
        self.row2RightAlert = row2RightAlert
        self.load1 = load1
        self.logicalCores = logicalCores
        self.loadSeverity = loadSeverity
        self.ssdSeverity = ssdSeverity
        self.listDetailLines = listDetailLines
        self.activeFaults = activeFaults
        self.updatedAt = updatedAt
    }

    public static let initial = M6MonitorSnapshot(
        severity: .unknown,
        symbol: M6Severity.unknown.symbol,
        row1Left: "M6  —/12w",
        row1Right: "L—",
        row1RightAlert: false,
        row2Left: "초기화 · 미확인",
        row2LeftAlert: false,
        row2Right: "SSD 미확인",
        row2RightAlert: false,
        load1: nil,
        logicalCores: 12,
        loadSeverity: .unknown,
        listDetailLines: ["M6 텔레메트리 수집 대기 · 미확인"],
        activeFaults: ["unverified"],
        updatedAt: .distantPast
    )

    public static let loadGaugeMinVisible: Double = 0.05

    public var loadGaugeCores: Double { Double(max(1, logicalCores)) }
    public var loadGaugeMaxScale: Double { loadGaugeCores * 1.25 }

    public var loadGaugeShowsFill: Bool {
        guard let load1, load1.isFinite else { return false }
        return load1 > Self.loadGaugeMinVisible
    }

    public var loadGaugeExceedsCores: Bool {
        guard let load1, load1.isFinite else { return false }
        return load1 > loadGaugeCores
    }

    /// Compares only the fields rendered in the capsule's 2-row M6 strip (`load1` quantized to 0.1 plus all gauge
    /// rendering branch boundaries: bar visibility `> 0.05`, logical-core reference tick `>=` / `>`, and full-bar clamp).
    /// Excludes `updatedAt`, `listDetailLines`, and `activeFaults`.
    public func capsuleVisuallyEqual(to other: M6MonitorSnapshot) -> Bool {
        let lhsFinite = load1.flatMap { $0.isFinite ? $0 : nil }
        let rhsFinite = other.load1.flatMap { $0.isFinite ? $0 : nil }
        let lhsLoad = lhsFinite.map { Int(($0 * 10).rounded()) }
        let rhsLoad = rhsFinite.map { Int(($0 * 10).rounded()) }
        let lhsAtOrAboveCores = lhsFinite.map { $0 >= loadGaugeCores } ?? false
        let rhsAtOrAboveCores = rhsFinite.map { $0 >= other.loadGaugeCores } ?? false
        let lhsClamped = lhsFinite.map { $0 >= loadGaugeMaxScale } ?? false
        let rhsClamped = rhsFinite.map { $0 >= other.loadGaugeMaxScale } ?? false
        return severity == other.severity
            && symbol == other.symbol
            && row1Left == other.row1Left
            && row1Right == other.row1Right
            && row1RightAlert == other.row1RightAlert
            && row2Left == other.row2Left
            && row2LeftAlert == other.row2LeftAlert
            && row2Right == other.row2Right
            && row2RightAlert == other.row2RightAlert
            && lhsLoad == rhsLoad
            && loadGaugeShowsFill == other.loadGaugeShowsFill
            && loadGaugeExceedsCores == other.loadGaugeExceedsCores
            && lhsAtOrAboveCores == rhsAtOrAboveCores
            && lhsClamped == rhsClamped
            && logicalCores == other.logicalCores
            && loadSeverity == other.loadSeverity
            && ssdSeverity == other.ssdSeverity
    }
}
