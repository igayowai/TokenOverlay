import Foundation

/// Owns the M6 monitor probes and `M6MonitorEngine` on a single serial utility queue.
/// Supports fast ticks (1–2s: SHM + slots + VM + storage + QoS) and slow ticks (30–60s: Paseo DB audit + Cargo config),
/// pause/resume lifecycle, and deduplicated delivery of `M6MonitorSnapshot` only on change.
public final class M6MonitorController {
    private let queue = DispatchQueue(label: "TokenOverlay.M6Monitor", qos: .utility)
    private let shmReader: M6ShmReader
    private let vmProbe: M6VmProbe
    private let storageProbe: M6StorageProbe
    private let sccacheProbe: M6SccacheProbe
    private let paseoAudit: M6PaseoAudit
    private let fallbackProcessProbe: M6ProcessProbe
    private let engine: M6MonitorEngine

    private var paused = false
    private var pausedAt: Date?
    private var fallbackProbeTicks = 0
    private var fallbackProbeActive = false
    private var vmSampleSeq: UInt64 = 0
    private var storageSampleSeq: UInt64 = 0
    private var lastShm: M6ShmSnapshot?
    private var lastSlots = M6SlotsSnapshot()
    private var lastVm: M6VmSnapshot?
    private var lastStorage: M6StorageSnapshot?
    private var lastQos: M6ProcessQoSSnapshot?
    private var lastAudit: M6PaseoAuditSnapshot?
    private var lastSccache: M6SccacheSnapshot?
    private var lastSnapshot: M6MonitorSnapshot = .initial

    public var onChange: ((M6MonitorSnapshot) -> Void)?

    public init(shmReader: M6ShmReader = M6ShmReader(),
                vmProbe: M6VmProbe = M6VmProbe(),
                storageProbe: M6StorageProbe = M6StorageProbe(),
                sccacheProbe: M6SccacheProbe = M6SccacheProbe(),
                paseoAudit: M6PaseoAudit = M6PaseoAudit(),
                fallbackProcessProbe: M6ProcessProbe = M6ProcessProbe(),
                engine: M6MonitorEngine = M6MonitorEngine()) {
        self.shmReader = shmReader
        self.vmProbe = vmProbe
        self.storageProbe = storageProbe
        self.sccacheProbe = sccacheProbe
        self.paseoAudit = paseoAudit
        self.fallbackProcessProbe = fallbackProcessProbe
        self.engine = engine
    }

    public var currentSnapshot: M6MonitorSnapshot {
        queue.sync { lastSnapshot }
    }

    public func pause(now: Date = Date()) {
        queue.async { [weak self] in
            guard let self else { return }
            self.paused = true
            if self.pausedAt == nil { self.pausedAt = now }
        }
    }

    public func resume(now: Date = Date()) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.paused, let pAt = self.pausedAt, now.timeIntervalSince(pAt) > 10.0 {
                // M06: reset transient hysteresis timers & short-term delta baselines after >10s pause gap
                self.engine.resetTransientTimers()
                self.vmProbe.reset()
                self.storageProbe.resetBaselinesOnly()
                self.fallbackProcessProbe.reset()
                self.fallbackProbeTicks = 0
                self.fallbackProbeActive = false
            }
            self.paused = false
            self.pausedAt = nil
        }
    }

    /// Runs a fast probe pass (SHM + slots + VM + IOKit storage + V6 QoS) asynchronously on the monitor queue.
    /// Pass `qosFromCpuTop` when `cpuMeterEnabled == true` to avoid duplicating `KERN_PROC_ALL` + `RUSAGE_INFO_V6`.
    public func tickFast(qosFromCpuTop: M6ProcessQoSSnapshot? = nil, now: Date = Date()) {
        queue.async { [weak self] in
            guard let self, !self.paused else { return }
            self.runFastLocked(qosFromCpuTop: qosFromCpuTop, now: now)
        }
    }

    /// Runs a slow probe pass (`paseo.db` incremental 1h audit + `~/.cargo/config.toml`) asynchronously.
    public func tickSlow(now: Date = Date()) {
        queue.async { [weak self] in
            guard let self, !self.paused else { return }
            self.runSlowLocked(now: now)
        }
    }

    /// Synchronous fast tick for deterministic tests.
    @discardableResult
    public func tickFastSync(qosFromCpuTop: M6ProcessQoSSnapshot? = nil, now: Date = Date()) -> M6MonitorSnapshot {
        queue.sync {
            guard !paused else { return lastSnapshot }
            return runFastLocked(qosFromCpuTop: qosFromCpuTop, now: now)
        }
    }

    /// Synchronous slow tick for deterministic tests.
    @discardableResult
    public func tickSlowSync(now: Date = Date()) -> M6PaseoAuditSnapshot {
        queue.sync {
            guard !paused else { return lastAudit ?? M6PaseoAuditSnapshot(available: false, updatedAt: now) }
            return runSlowLocked(now: now)
        }
    }

    // MARK: - Queue-isolated helpers

    @discardableResult
    private func runFastLocked(qosFromCpuTop: M6ProcessQoSSnapshot?, now: Date) -> M6MonitorSnapshot {
        autoreleasepool {
            let storage = storageProbe.sample(now: now, includeLeakScan: false)
            let vm = vmProbe.sample(now: now)
            let shm = shmReader.readShm()
            let slots = shmReader.readSlots(externalMounted: storage.externalMounted)
            let qos: M6ProcessQoSSnapshot
            if let external = qosFromCpuTop {
                if fallbackProbeActive {
                    fallbackProcessProbe.reset()
                    fallbackProbeTicks = 0
                    fallbackProbeActive = false
                }
                qos = external
            } else {
                // B01 + M08: when cpuMeterEnabled == false, sample fallback V6 reference probe on a 10s cadence
                // (tick 0 baseline, tick 5 = +10s, ...) to stay strictly under the <0.30% 1-core observer budget.
                fallbackProbeActive = true
                let shouldSampleFallback = (fallbackProbeTicks % 5 == 0) || (lastQos == nil)
                fallbackProbeTicks += 1
                qos = shouldSampleFallback ? fallbackProcessProbe.sample() : (lastQos ?? fallbackProcessProbe.sample())
            }
            let sccache: M6SccacheSnapshot
            if var cached = lastSccache {
                cached.daemonRunning = qos.sccacheRunning
                sccache = cached
            } else {
                sccache = sccacheProbe.sample(daemonRunning: qos.sccacheRunning)
            }

            vmSampleSeq &+= 1
            if vmSampleSeq == 0 { vmSampleSeq = 1 }
            storageSampleSeq &+= 1
            if storageSampleSeq == 0 { storageSampleSeq = 1 }

            lastStorage = storage
            lastVm = vm
            lastShm = shm
            lastSlots = slots
            lastQos = qos
            lastSccache = sccache

            let inputs = M6EngineInputs(
                shm: shm,
                slots: slots,
                vm: vm,
                storage: storage,
                audit: lastAudit,
                sccache: sccache,
                qos: qos,
                vmSampleID: vmSampleSeq,
                storageSampleID: storageSampleSeq
            )
            let snapshot = engine.evaluate(inputs, now: now)
            deliverIfChangedLocked(snapshot)
            return snapshot
        }
    }

    @discardableResult
    private func runSlowLocked(now: Date) -> M6PaseoAuditSnapshot {
        autoreleasepool {
            let audit = paseoAudit.scan(now: now)
            lastAudit = audit
            let leakMB = storageProbe.sampleSlowLeak()
            if var st = lastStorage {
                st.internalLeakDeltaMB = leakMB
                lastStorage = st
            }
            // M01: periodically verify SHM object inode/generation on slow ticks
            let shm = shmReader.readShm(verifyReconnect: true)
            lastShm = shm
            let sccache = sccacheProbe.sample(daemonRunning: lastQos?.sccacheRunning ?? false)
            lastSccache = sccache

            if lastVm != nil || lastStorage != nil {
                // B09: pass cached vmSampleSeq/storageSampleSeq so engine NEVER double-counts VM/storage tick counters
                let inputs = M6EngineInputs(
                    shm: lastShm,
                    slots: lastSlots,
                    vm: lastVm,
                    storage: lastStorage,
                    audit: lastAudit,
                    sccache: lastSccache,
                    qos: lastQos,
                    vmSampleID: vmSampleSeq,
                    storageSampleID: storageSampleSeq
                )
                let snapshot = engine.evaluate(inputs, now: now)
                deliverIfChangedLocked(snapshot)
            }
            return audit
        }
    }

    private func deliverIfChangedLocked(_ next: M6MonitorSnapshot) {
        if lastSnapshot.capsuleVisuallyEqual(to: next)
            && lastSnapshot.listDetailLines == next.listDetailLines
            && lastSnapshot.activeFaults == next.activeFaults {
            lastSnapshot.updatedAt = next.updatedAt
            return
        }
        lastSnapshot = next
        onChange?(next)
    }
}
