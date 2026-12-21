import Foundation

/// Inputs delivered to one deterministic evaluation step of `M6MonitorEngine`.
public struct M6EngineInputs: Equatable, Sendable {
    public var shm: M6ShmSnapshot?
    public var slots: M6SlotsSnapshot
    public var vm: M6VmSnapshot?
    public var storage: M6StorageSnapshot?
    public var audit: M6PaseoAuditSnapshot?
    public var sccache: M6SccacheSnapshot?
    public var qos: M6ProcessQoSSnapshot?
    /// Monotonic sample ID incremented ONLY on fresh fast VM ticks (0 = treat every `evaluate` as new sample).
    public var vmSampleID: UInt64
    /// Monotonic sample ID incremented ONLY on fresh fast storage ticks (0 = treat every `evaluate` as new sample).
    public var storageSampleID: UInt64

    public init(shm: M6ShmSnapshot? = nil, slots: M6SlotsSnapshot = M6SlotsSnapshot(),
                vm: M6VmSnapshot? = nil, storage: M6StorageSnapshot? = nil,
                audit: M6PaseoAuditSnapshot? = nil, sccache: M6SccacheSnapshot? = nil,
                qos: M6ProcessQoSSnapshot? = nil, vmSampleID: UInt64 = 0, storageSampleID: UInt64 = 0) {
        self.shm = shm
        self.slots = slots
        self.vm = vm
        self.storage = storage
        self.audit = audit
        self.sccache = sccache
        self.qos = qos
        self.vmSampleID = vmSampleID
        self.storageSampleID = storageSampleID
    }
}

/// Deterministic state machine for the M6 Local Compute Monitor.
/// Implements the 6-defect priority table, entry hysteresis, clear dwell timers,
/// and strict epistemic honesty (unverified/missing signals always show `?` / `미확인`, never `"정상"`).
public final class M6MonitorEngine {
    public static let faultExternalUnmounted = "external_unmounted"
    public static let faultMemorySwapPressure = "memory_swap_pressure"
    public static let faultSSDCritical = "ssd_critical"
    public static let faultSSDWarning = "ssd_warning"
    public static let faultCPUCritical = "cpu_critical"
    public static let faultCPUWarning = "cpu_warning"
    public static let faultQoSCritical = "qos_critical"
    public static let faultQoSWarning = "qos_warning"
    public static let faultRuleRegression = "rule_regression"
    public static let faultUnverified = "unverified"
    /// Hold window (seconds) for surfacing recently completed short `m6-run` bursts from the SHM ring
    /// when no slot is currently active at the 2s poll instant.
    public static let recentBurstWindowSeconds: TimeInterval = 10.0

    /// Priority 5 (QoS background degradation) stays as a reference signal in Ctrl detail by default
    /// until controlled V2 validation passes.
    public var qosAlarmEnabled: Bool

    // Priority 1: External SSD unmounted (2 consecutive ticks >= 2s to enter; 5s dwell to clear)
    private var unmountedConsecutiveTicks = 0
    private var unmountedFirstAt: Date?
    private var unmountedActive = false
    private var mountedClearSince: Date?

    // Priority 2: Active swap thrashing / severe memory pressure
    private var swapoutConsecutiveTicks = 0
    private var lowRamSince: Date?
    private var swapZeroSince: Date?
    private var memPressureActive = false
    private var memClearSince: Date?
    private var memTriggeredBySwap = false
    private var memTriggeredByPressure = false
    private var memTriggeredByLowRam = false

    // Priority 3: Internal SSD headroom / leak (60s dwell to clear)
    private var ssdSeverity: M6Severity = .normal // .normal, .warning, or .critical
    private var ssdClearSince: Date?

    // Priority 4: CPU oversubscription (10s entry; load1 < 8.5 for 15s + 10s dwell to clear)
    private var cpuWarnSince: Date?
    private var cpuCritSince: Date?
    private var cpuSeverity: M6Severity = .normal
    private var cpuClearSince: Date?

    // Priority 5: QoS background degradation (6s crit / 12s warn; 10s dwell < 0.20 to clear)
    private var qosCritSince: Date?
    private var qosWarnSince: Date?
    private var qosSeverity: M6Severity = .normal
    private var qosClearSince: Date?

    // Priority 6: Agent rule regression / Cargo config invalid (30s dwell to clear)
    private var ruleRegressionActive = false
    private var ruleClearSince: Date?

    // B09 & M06: sample deduplication and pause/sleep gap detection
    private var lastVmSampleID: UInt64 = 0
    private var lastStorageSampleID: UInt64 = 0
    private var lastEvaluatedAt: Date?

    public init(qosAlarmEnabled: Bool = false) {
        self.qosAlarmEnabled = qosAlarmEnabled
    }

    public func reset() {
        resetTransientTimers()
        unmountedActive = false
        memPressureActive = false
        memTriggeredBySwap = false
        memTriggeredByPressure = false
        memTriggeredByLowRam = false
        ssdSeverity = .normal
        cpuSeverity = .normal
        qosSeverity = .normal
        ruleRegressionActive = false
        lastVmSampleID = 0
        lastStorageSampleID = 0
        lastEvaluatedAt = nil
    }

    /// M06: Resets continuous entry hysteresis and clear-dwell timers (e.g. after pause/sleep > 15s or clock jump)
    /// without clearing already-active alarms, so isolated spikes across a long pause never merge into a sustained fault.
    public func resetTransientTimers() {
        unmountedConsecutiveTicks = 0
        unmountedFirstAt = nil
        mountedClearSince = nil
        swapoutConsecutiveTicks = 0
        lowRamSince = nil
        swapZeroSince = nil
        memClearSince = nil
        ssdClearSince = nil
        cpuWarnSince = nil
        cpuCritSince = nil
        cpuClearSince = nil
        qosCritSince = nil
        qosWarnSince = nil
        qosClearSince = nil
        ruleClearSince = nil
    }

    private struct FaultCandidate {
        var id: String
        var severity: M6Severity
        var priority: Int
        var row2Text: String
    }

    public func evaluate(_ inputs: M6EngineInputs, now: Date = Date()) -> M6MonitorSnapshot {
        // M06: automatically reset continuous entry & clear timers across sleep/pause gaps (> 15s) or backward clock jumps
        if let prev = lastEvaluatedAt {
            let gap = now.timeIntervalSince(prev)
            if gap > 15.0 || gap < 0 {
                resetTransientTimers()
            }
        }
        lastEvaluatedAt = now

        // B09: only advance tick-counted states on fresh fast samples (sampleID == 0 treats every call as new for unit tests)
        let isNewVmSample = (inputs.vmSampleID == 0) || (inputs.vmSampleID != lastVmSampleID)
        let isNewStorageSample = (inputs.storageSampleID == 0) || (inputs.storageSampleID != lastStorageSampleID)

        updatePriority1External(inputs.storage, isNewSample: isNewStorageSample, now: now)
        updatePriority2Memory(inputs.vm, isNewSample: isNewVmSample, now: now)
        updatePriority3SSD(inputs.storage, now: now)
        updatePriority4CPU(inputs.vm, now: now)
        updatePriority5QoS(inputs.qos, now: now)
        updatePriority6RuleRegression(inputs.audit, sccache: inputs.sccache, now: now)

        if inputs.vmSampleID > 0 { lastVmSampleID = inputs.vmSampleID }
        if inputs.storageSampleID > 0 { lastStorageSampleID = inputs.storageSampleID }

        // B08: require ALL core signals valid before allowing .normal or .active
        let vmReady = (inputs.vm?.available == true
                       && inputs.vm?.load1 != nil
                       && inputs.vm?.availRamGiB != nil
                       && inputs.vm?.pressureLevel != nil
                       && inputs.vm?.swapoutsDeltaPages != nil)
        let storageReady = (inputs.storage?.rootAvailGiB != nil
                            && (inputs.storage?.externalMounted == false || inputs.storage?.externalTransport != .unknown))
        let auditReady = (inputs.audit?.available == true)
        let shmReady = (inputs.shm?.available == true)
        let hasUnverified = !vmReady || !storageReady || !auditReady || !shmReady

        let regCount = inputs.audit?.totalRegressions1h ?? 0
        var candidates: [FaultCandidate] = []

        if unmountedActive {
            let text = inputs.slots.usingFallbackTmp ? "⚠ 외장 해제 · /tmp 폴백" : "⚠ 외장 해제됨"
            candidates.append(FaultCandidate(id: Self.faultExternalUnmounted, severity: .critical, priority: 1, row2Text: text))
        }
        if memPressureActive {
            let text: String
            if memTriggeredBySwap {
                text = auditReady ? "⚠ 스왑↑ · 회귀 \(regCount)" : "⚠ 스왑↑"
            } else if memTriggeredByPressure {
                text = "⚠ 메모리 압박 위험"
            } else {
                text = "⚠ 가용 RAM 부족"
            }
            candidates.append(FaultCandidate(id: Self.faultMemorySwapPressure, severity: .critical, priority: 2, row2Text: text))
        }
        if ssdSeverity >= .warning {
            let text = (inputs.storage?.internalLeakDeltaMB ?? 0) >= 50.0 ? "⚠ 내장 /tmp·캐시 유출" : "⚠ 내장 SSD 부족"
            let id = ssdSeverity == .critical ? Self.faultSSDCritical : Self.faultSSDWarning
            candidates.append(FaultCandidate(id: id, severity: ssdSeverity, priority: 3, row2Text: text))
        }
        if cpuSeverity >= .warning {
            let text = auditReady ? "⚠ CPU 과부하 · 회귀 \(regCount)" : "⚠ CPU 과부하"
            let id = cpuSeverity == .critical ? Self.faultCPUCritical : Self.faultCPUWarning
            candidates.append(FaultCandidate(id: id, severity: cpuSeverity, priority: 4, row2Text: text))
        }
        if qosAlarmEnabled && qosSeverity >= .warning {
            let id = qosSeverity == .critical ? Self.faultQoSCritical : Self.faultQoSWarning
            candidates.append(FaultCandidate(id: id, severity: qosSeverity, priority: 5, row2Text: "⚠ QoS 백그라운드 저하"))
        }
        if ruleRegressionActive {
            let text: String
            if let sc = inputs.sccache, !sc.configValid {
                text = "⚠ Cargo 외장설정 확인"
            } else if let audit = inputs.audit, audit.fixedJ12Regressions1h >= 1 {
                text = "⚠ 고정 -j12 · 회귀 \(regCount)"
            } else {
                text = "⚠ 규칙 회귀 \(regCount)건"
            }
            candidates.append(FaultCandidate(id: Self.faultRuleRegression, severity: .warning, priority: 6, row2Text: text))
        }

        // M07: sort faults by (severity DESC, priority ASC) so Critical ALWAYS wins Row 2 over Warning
        candidates.sort {
            if $0.severity != $1.severity { return $0.severity > $1.severity }
            return $0.priority < $1.priority
        }

        var faults = candidates.map(\.id)
        var severity: M6Severity = candidates.first?.severity ?? .normal

        let recent = (inputs.slots.activeSlots == 0) ? Self.recentBurst(shm: inputs.shm, now: now) : nil

        if severity < .warning {
            if hasUnverified {
                severity = .unknown
                faults.append(Self.faultUnverified)
            } else if inputs.slots.activeSlots > 0 || recent != nil {
                severity = .active
            } else {
                severity = .normal
            }
        }

        // Row 1 Left: M6 worker budget (live slot sum, else 10s SHM recent peak-hold `~Nw`, else `0`)
        let cores = max(1, inputs.vm?.logicalCores ?? 12)
        let load1 = inputs.vm?.load1
        let loadSeverity: M6Severity
        if let load1 {
            if cpuSeverity == .critical || load1 > 13.5 {
                loadSeverity = .critical
            } else if cpuSeverity == .warning || load1 > 10.5 {
                loadSeverity = .warning
            } else {
                loadSeverity = .normal
            }
        } else {
            loadSeverity = .unknown
        }

        let row1Left: String
        if !vmReady {
            row1Left = "M6  —/\(cores)w"
        } else if inputs.slots.activeSlots > 0 {
            row1Left = "M6  \(inputs.slots.reservedWorkers)/\(cores)w (\(inputs.slots.activeSlots))"
        } else if let recent {
            row1Left = "M6  ~\(recent.peakWorkers)/\(cores)w"
        } else {
            row1Left = "M6  0/\(cores)w"
        }

        // Row 1 Right: Tabular 1-minute load readout paired with the visual 12-core gauge bar
        let row1Right: String
        if let load1 {
            let bang = (cpuSeverity >= .warning) ? "!" : ""
            row1Right = String(format: "L%.1f%@", load1, bang)
        } else {
            row1Right = "L—"
        }
        let row1RightAlert = (cpuSeverity >= .warning)

        // Row 2 Right: Internal SSD headroom & leak delta
        let (row2Right, row2RightAlert) = formatSSDRight(inputs.storage, ssdSeverity: ssdSeverity)

        // Row 2 Left: Highest-severity fault > unverified > active slots > idle summary
        let (row2Left, row2LeftAlert) = formatRow2Left(
            topFault: candidates.first,
            inputs: inputs,
            auditReady: auditReady,
            shmReady: shmReady,
            vmReady: vmReady
        )

        // Ctrl Hover Detail Lines (2-3 concise lines, including external USB/TB bus badge; zero raw commands or secrets)
        let detailLines = buildDetailLines(inputs: inputs)

        return M6MonitorSnapshot(
            severity: severity,
            symbol: severity.symbol,
            row1Left: row1Left,
            row1Right: row1Right,
            row1RightAlert: row1RightAlert,
            row2Left: row2Left,
            row2LeftAlert: row2LeftAlert,
            row2Right: row2Right,
            row2RightAlert: row2RightAlert,
            load1: load1,
            logicalCores: cores,
            loadSeverity: loadSeverity,
            ssdSeverity: ssdSeverity,
            listDetailLines: detailLines,
            activeFaults: faults,
            updatedAt: now
        )
    }

    // MARK: - Priority State Transitions

    private func updatePriority1External(_ storage: M6StorageSnapshot?, isNewSample: Bool, now: Date) {
        guard let storage else {
            mountedClearSince = nil
            return
        }
        if !storage.externalMounted {
            mountedClearSince = nil
            if isNewSample {
                unmountedConsecutiveTicks += 1
                if unmountedFirstAt == nil { unmountedFirstAt = now }
                if unmountedConsecutiveTicks >= 2 {
                    let elapsed = now.timeIntervalSince(unmountedFirstAt ?? now)
                    if elapsed >= 1.8 {
                        unmountedActive = true
                    }
                }
            }
        } else {
            unmountedConsecutiveTicks = 0
            unmountedFirstAt = nil
            if unmountedActive {
                // B08: require remapped transport (not .unknown) before clearing unmount alarm
                if storage.externalTransport != .unknown {
                    if mountedClearSince == nil { mountedClearSince = now }
                    if now.timeIntervalSince(mountedClearSince!) >= 5.0 {
                        unmountedActive = false
                        mountedClearSince = nil
                    }
                } else {
                    mountedClearSince = nil
                }
            }
        }
    }

    private func updatePriority2Memory(_ vm: M6VmSnapshot?, isNewSample: Bool, now: Date) {
        // B08: NEVER substitute defaults for missing VM signals or advance clear timers when unavailable
        guard let vm, vm.available else {
            lowRamSince = nil
            swapZeroSince = nil
            memClearSince = nil
            return
        }

        if let swapDelta = vm.swapoutsDeltaPages {
            if swapDelta > 0 {
                if isNewSample { swapoutConsecutiveTicks += 1 }
                swapZeroSince = nil
            } else {
                swapoutConsecutiveTicks = 0
                if swapZeroSince == nil { swapZeroSince = now }
            }
        } else {
            swapoutConsecutiveTicks = 0
            swapZeroSince = nil
        }

        if let availRam = vm.availRamGiB {
            if availRam < 3.0 {
                if lowRamSince == nil { lowRamSince = now }
            } else {
                lowRamSince = nil
            }
        } else {
            lowRamSince = nil
        }

        let pressureTrig = (vm.pressureLevel.map { $0 >= 4 }) ?? false
        let swapTrig: Bool
        if let swapDelta = vm.swapoutsDeltaPages, swapDelta > 0, let swap10s = vm.swapoutWindow10sBytes {
            swapTrig = swapoutConsecutiveTicks >= 3 && swap10s >= (64 * 1024 * 1024)
        } else {
            swapTrig = false
        }
        let ramTrig = (vm.availRamGiB != nil) && (lowRamSince.map { now.timeIntervalSince($0) >= 5.0 } ?? false)

        if pressureTrig || swapTrig || ramTrig {
            memPressureActive = true
            memClearSince = nil
            if swapTrig { memTriggeredBySwap = true }
            if pressureTrig { memTriggeredByPressure = true }
            if ramTrig { memTriggeredByLowRam = true }
        } else if memPressureActive {
            // B08: ALL memory signals must be present and healthy to advance clear dwell
            if let pressure = vm.pressureLevel,
               let availRam = vm.availRamGiB,
               vm.swapoutsDeltaPages != nil,
               let zeroSince = swapZeroSince,
               pressure <= 1,
               availRam >= 4.5,
               now.timeIntervalSince(zeroSince) >= 15.0 {
                if memClearSince == nil { memClearSince = now }
                if now.timeIntervalSince(memClearSince!) >= 10.0 {
                    memPressureActive = false
                    memClearSince = nil
                    memTriggeredBySwap = false
                    memTriggeredByPressure = false
                    memTriggeredByLowRam = false
                }
            } else {
                memClearSince = nil
            }
        }
    }

    private func updatePriority3SSD(_ storage: M6StorageSnapshot?, now: Date) {
        guard let storage, let avail = storage.rootAvailGiB else {
            ssdClearSince = nil
            return
        }
        let leak = storage.internalLeakDeltaMB

        if avail < 15.0 || (leak.map { $0 >= 200.0 } ?? false) {
            ssdSeverity = .critical
            ssdClearSince = nil
        } else if avail < 30.0 || (leak.map { $0 >= 50.0 } ?? false) {
            if ssdSeverity != .critical {
                ssdSeverity = .warning
            }
            ssdClearSince = nil
        } else if ssdSeverity != .normal {
            // B08: require verified leak < 30M (not nil) and avail >= 32G to clear SSD alarm
            let clearOk = avail >= 32.0 && (leak.map { $0 < 30.0 } ?? false)
            if clearOk {
                if ssdClearSince == nil { ssdClearSince = now }
                if now.timeIntervalSince(ssdClearSince!) >= 60.0 {
                    ssdSeverity = .normal
                    ssdClearSince = nil
                }
            } else {
                ssdClearSince = nil
            }
        }
    }

    private func updatePriority4CPU(_ vm: M6VmSnapshot?, now: Date) {
        guard let vm, vm.available, let load1 = vm.load1 else {
            cpuCritSince = nil
            cpuWarnSince = nil
            cpuClearSince = nil
            return
        }

        if load1 >= 14.0 {
            if cpuCritSince == nil { cpuCritSince = now }
            if cpuWarnSince == nil { cpuWarnSince = now }
            cpuClearSince = nil
            if now.timeIntervalSince(cpuCritSince!) >= 10.0 {
                cpuSeverity = .critical
            } else if now.timeIntervalSince(cpuWarnSince!) >= 10.0 {
                cpuSeverity = max(cpuSeverity, .warning)
            }
        } else if load1 >= 10.0 {
            cpuCritSince = nil
            if cpuWarnSince == nil { cpuWarnSince = now }
            cpuClearSince = nil
            if now.timeIntervalSince(cpuWarnSince!) >= 10.0 {
                cpuSeverity = max(cpuSeverity, .warning)
            }
        } else {
            cpuCritSince = nil
            cpuWarnSince = nil
            if cpuSeverity != .normal {
                if load1 < 8.5 {
                    if cpuClearSince == nil { cpuClearSince = now }
                    if now.timeIntervalSince(cpuClearSince!) >= 15.0 {
                        cpuSeverity = .normal
                        cpuClearSince = nil
                    }
                } else {
                    cpuClearSince = nil
                }
            }
        }
    }

    private func updatePriority5QoS(_ qos: M6ProcessQoSSnapshot?, now: Date) {
        guard let qos, qos.available else {
            qosCritSince = nil
            qosWarnSince = nil
            qosClearSince = nil
            return
        }
        if qos.activeWorkerCount > 0 && qos.maxWorkerBgShare >= 0.50 {
            if qosCritSince == nil { qosCritSince = now }
            qosClearSince = nil
            if now.timeIntervalSince(qosCritSince!) >= 6.0 {
                qosSeverity = .critical
            }
        } else {
            qosCritSince = nil
        }

        if qos.activeWorkerCount > 0 && qos.maxWorkerUtilityShare >= 0.80 {
            if qosWarnSince == nil { qosWarnSince = now }
            qosClearSince = nil
            if now.timeIntervalSince(qosWarnSince!) >= 12.0 {
                qosSeverity = max(qosSeverity, .warning)
            }
        } else {
            qosWarnSince = nil
        }

        if qosSeverity != .normal && qosCritSince == nil && qosWarnSince == nil {
            let clearOk = qos.activeWorkerCount == 0 || (qos.maxWorkerBgShare < 0.20 && qos.maxWorkerUtilityShare < 0.20)
            if clearOk {
                if qosClearSince == nil { qosClearSince = now }
                if now.timeIntervalSince(qosClearSince!) >= 10.0 {
                    qosSeverity = .normal
                    qosClearSince = nil
                }
            } else {
                qosClearSince = nil
            }
        }
    }

    private func updatePriority6RuleRegression(_ audit: M6PaseoAuditSnapshot?, sccache: M6SccacheSnapshot?, now: Date) {
        let auditViolation = (audit?.available == true) && ((audit!.totalRegressions1h >= 3) || (audit!.fixedJ12Regressions1h >= 1))
        let cargoViolation = (sccache != nil) && !sccache!.configValid

        if auditViolation || cargoViolation {
            ruleRegressionActive = true
            ruleClearSince = nil
        } else if ruleRegressionActive {
            // B08: require BOTH audit and sccache explicitly verified healthy before advancing clear dwell
            let canVerifyClear = (audit?.available == true) && (sccache?.configValid == true)
            if canVerifyClear {
                if ruleClearSince == nil { ruleClearSince = now }
                if now.timeIntervalSince(ruleClearSince!) >= 30.0 {
                    ruleRegressionActive = false
                    ruleClearSince = nil
                }
            } else {
                ruleClearSince = nil
            }
        }
    }

    // MARK: - Formatting

    private func formatBusBadge(_ storage: M6StorageSnapshot?, unmountedFault: Bool) -> (String, Bool) {
        guard let storage else { return ("버스 미확인", false) }
        if unmountedFault || !storage.externalMounted {
            return ("⚠ 외장 해제됨", true)
        }
        switch storage.externalTransport {
        case .usb:
            if let gbps = storage.externalLinkSpeedGbps, gbps >= 1.0 {
                return ("USB \(Int(gbps.rounded()))G", false)
            }
            return ("USB", false)
        case .thunderboltPCIe:
            if let gbps = storage.externalLinkSpeedGbps, gbps >= 40.0 {
                return ("TB \(Int(gbps.rounded()))G", false)
            }
            return ("PCIe/TB", false)
        case .unmounted:
            return ("⚠ 외장 해제됨", true)
        case .unknown:
            return ("버스 미확인", false)
        }
    }

    private func formatSSDRight(_ storage: M6StorageSnapshot?, ssdSeverity: M6Severity) -> (String, Bool) {
        guard let storage, let avail = storage.rootAvailGiB else {
            return ("SSD 미확인", false)
        }
        let availStr = "SSD \(Int(avail.rounded()))G"
        if let leak = storage.internalLeakDeltaMB, leak >= 10.0 {
            return ("\(availStr) +\(Int(leak.rounded()))M", ssdSeverity >= .warning)
        }
        return (availStr, ssdSeverity >= .warning)
    }

    private func formatRow2Left(topFault: FaultCandidate?, inputs: M6EngineInputs,
                                auditReady: Bool, shmReady: Bool, vmReady: Bool) -> (String, Bool) {
        if let fault = topFault {
            return (fault.row2Text, true)
        }

        if !auditReady {
            return ("감사 미확인", false)
        }

        let regCount = inputs.audit?.totalRegressions1h ?? 0
        if !shmReady {
            return ("조율 미확인 · 회귀 \(regCount)", false)
        }
        if !vmReady {
            return ("VM 미확인 · 회귀 \(regCount)", false)
        }

        if inputs.slots.activeSlots > 0 {
            let profiles = inputs.slots.uniqueProfiles.prefix(2).joined(separator: "·")
            let label = profiles.isEmpty ? "작업 \(inputs.slots.activeSlots)" : profiles
            return ("\(label) · 회귀 \(regCount)", false)
        }

        if let shm = inputs.shm, shm.available {
            return ("조율 \(shm.totalStarted)회 · 회귀 \(regCount)", false)
        }
        return ("조율 미확인 · 회귀 \(regCount)", false)
    }

    private func buildDetailLines(inputs: M6EngineInputs) -> [String] {
        var lines: [String] = []

        // Line 1: Paseo 1h audit estimate (never raw commands; epistemic .estimatedReference)
        if let audit = inputs.audit, audit.available {
            var line = "1h Paseo 추정 · 셸 \(audit.shellCommands1h) · m6조율 \(audit.m6CoordinatorCalls1h) · 회귀 \(audit.totalRegressions1h) (j12:\(audit.fixedJ12Regressions1h) grep:\(audit.grepRegressions1h) find:\(audit.findRegressions1h) tmp:\(audit.internalTmpLeaks1h))"
            if audit.repeatReads1h > 0 { line += " · 반복읽기 \(audit.repeatReads1h)" }
            if audit.largeOutputs1h > 0 { line += " · 대형출력 \(audit.largeOutputs1h)" }
            lines.append(line)
        } else {
            lines.append("1h Paseo 추정 · 미확인 (paseo.db 읽기 대기)")
        }

        // Line 2: Disk I/O (root & external) + sccache
        var diskParts: [String] = []
        if let st = inputs.storage {
            if let rIO = st.rootIO {
                let wr = rIO.writeMBPerSec.map { String(format: "%.1fMB/s", $0) } ?? "—"
                diskParts.append("\(rIO.bsdName) 쓰기 \(wr)")
            }
            if st.externalMounted {
                let bus = formatBusBadge(st, unmountedFault: false).0
                if let eIO = st.externalIO {
                    let wr = eIO.writeMBPerSec.map { String(format: "%.1fMB/s", $0) } ?? "—"
                    let lat = eIO.avgWriteLatencyMs.map { String(format: " %.1fms", $0) } ?? ""
                    let err = (eIO.errorsWriteDelta ?? 0) > 0 ? " 오류 \(eIO.errorsWriteDelta!)" : ""
                    diskParts.append("\(eIO.bsdName) \(bus) 쓰기 \(wr)\(lat)\(err)")
                } else {
                    diskParts.append("외장 \(bus)")
                }
            } else {
                diskParts.append("외장 해제됨")
            }
        }
        if let sc = inputs.sccache {
            let state = sc.configValid ? (sc.daemonRunning ? "실행중" : "대기/미확인") : "설정 확인"
            diskParts.append("sccache \(state)")
        } else {
            diskParts.append("sccache 미확인")
        }
        lines.append(diskParts.isEmpty ? "디스크·캐시 · 미확인" : diskParts.joined(separator: " · "))

        // Line 3: RAM + V6 QoS/ptime reference note
        var sysParts: [String] = []
        if let vm = inputs.vm, vm.available {
            if let avail = vm.availRamGiB {
                sysParts.append(String(format: "가용 RAM %.1fG", avail))
            }
            if let p = vm.pressureLevel {
                let pText = p <= 1 ? "정상" : (p == 2 ? "주의" : "위험")
                sysParts.append("압박 \(pText)")
            }
        } else {
            sysParts.append("RAM 미확인")
        }
        if let qos = inputs.qos, qos.available {
            let bgPct = Int((qos.bgShare * 100).rounded())
            let ptimeMs = qos.ptimeNs / 1_000_000
            let runMs = qos.runnableTimeNs / 1_000_000
            sysParts.append("참고 QoS bg \(bgPct)% · ptime \(ptimeMs)ms · run \(runMs)ms")
        } else {
            sysParts.append("참고 QoS 미확인")
        }
        lines.append(sysParts.joined(separator: " · "))

        return lines
    }

    /// Computes peak worker count across SHM ring entries that completed within `recentBurstWindowSeconds` of `now`.
    /// Rejects entries with zero timestamps, non-positive workers, or far-future timestamps (>5s ahead of `now`).
    private static func recentBurst(shm: M6ShmSnapshot?, now: Date) -> (peakWorkers: Int, runCount: Int)? {
        guard let shm, shm.available, !shm.recentRuns.isEmpty else { return nil }
        let nowSec = now.timeIntervalSince1970
        guard nowSec > 0 else { return nil }
        var peakWorkers = 0
        var runCount = 0
        for entry in shm.recentRuns {
            guard entry.workers > 0, entry.endUnixNs > 0 else { continue }
            let endSec = Double(entry.endUnixNs) / 1_000_000_000.0
            let age = nowSec - endSec
            guard age >= -5.0 && age <= recentBurstWindowSeconds else { continue }
            peakWorkers = max(peakWorkers, Int(entry.workers))
            runCount += 1
        }
        guard runCount > 0, peakWorkers > 0 else { return nil }
        return (peakWorkers, runCount)
    }
}
