import Foundation
import Darwin

/// Reads the CPU lines from this Mac every two seconds (Windows CpuTop.Sample): the process list from
/// `sysctl(KERN_PROC_ALL)`, each own process's processor time from `proc_pid_rusage` (Mach time units, converted with
/// `mach_timebase_info`), its program from `proc_pidpath`; a `claude` process's command line and, for orphaned work
/// or work Codex started, one variable of the environment from `sysctl(KERN_PROCARGS2)` (same user only). Not
/// thread-safe: one queue calls `sample()`. System services use a separate CPU-only reading from macOS ps.
public final class CpuTopSampler {
    struct V6Reading {
        var cpuNs: UInt64
        var childCpuNs: UInt64 = 0
        var startAbstime: UInt64 = 0
        var bgNs: UInt64 = 0
        var utilNs: UInt64 = 0
        var ptimeNs: UInt64 = 0
        var runnableRaw: UInt64 = 0
        var pageWaitNs: UInt64 = 0
        var logicalWrites: UInt64 = 0
    }

    enum RusageResult {
        case ok(V6Reading)
        case notFound       // ESRCH: process exited / reaped or zombie unreadable via proc_pid_rusage
        case error(Int32)   // EPERM or other non-ESRCH error: never treat as exited
    }

    struct ProcKey: Hashable {
        var pid: Int32
        var created: Int64
    }

    struct Tracked {
        var parent: Int32
        var created: Int64
        var cpu: UInt64
        var childCpu: UInt64
        var bgNs: UInt64
        var utilNs: UInt64
        var ptimeNs: UInt64
        var runnableRaw: UInt64
        var pageWaitNs: UInt64
        var logicalWrites: UInt64
        var path: String
        var session: String?
        /// Strictly self-only per-slot processor time and QoS deltas so M6 telemetry ratios stay exact.
        var recent = [Int64](repeating: 0, count: CpuTopSampler.window)
        var recentBg = [UInt64](repeating: 0, count: CpuTopSampler.window)
        var recentUtil = [UInt64](repeating: 0, count: CpuTopSampler.window)
        var recentPtime = [UInt64](repeating: 0, count: CpuTopSampler.window)
        var recentRunnable = [UInt64](repeating: 0, count: CpuTopSampler.window)
        var recentPageWait = [UInt64](repeating: 0, count: CpuTopSampler.window)
        var recentLogicalWrites = [UInt64](repeating: 0, count: CpuTopSampler.window)
        /// CLAUDE_CODE_SESSION_ID from the environment: not read yet (nil), none (""), or the id.
        var environment: String?
        /// CODEX_THREAD_ID from the environment, the same way.
        var codexThread: String?
        /// PASEO_AGENT_ID from the environment, the same way.
        var paseoAgent: String?
    }

    /// Other accounts cannot be queried with proc_pid_rusage. Keep system services out of the
    /// session/launcher, child-reaping and M6 QoS pipelines. No arguments, environment or paths.
    struct SystemCPU {
        private struct Reading {
            let created: Int64
            let uid: uid_t
            let ns: Int64
        }
        private var previous: [Int32: Reading] = [:]
        private var previousStart: Int64?

        static func isService(_ entry: Entry, uid: uid_t) -> Bool {
            entry.pid > 0 && entry.uid != uid && entry.uid < 500 && !entry.isZombie && !entry.name.isEmpty
        }

        static let indexers: Set<String> = [
            "mds", "mds_stores", "mds_sync",
            "mdworker", "mdworker_shared", "mdworker32",
            "mdbulkimport", "mdwrite",
            "corespotlightd", "managedcorespotl", "managedcorespotlightd",
        ]

        static func isSpotlightServiceName(_ name: String) -> Bool {
            indexers.contains(name)
                || name == "spotlightknowled"
                || name == "spotlightknowledged"
                || name.hasPrefix("spotlightknowledged.")
        }

        /// Spotlight also runs workers/UI as the logged-in user. Only merge Apple's own system binaries.
        static func isSpotlightUserProcess(_ p: CpuTop.Proc) -> Bool {
            if p.path.hasPrefix("/System/Library/"), p.path.contains("/Metadata.framework/"),
               indexers.contains(p.exe) {
                return true
            }
            if p.path.hasPrefix("/usr/libexec/spotlightknowledged"),
               p.exe == "spotlightknowledged" || p.exe.hasPrefix("spotlightknowledged.") {
                return true
            }
            if p.path.hasPrefix("/System/Library/CoreServices/Spotlight.app/") {
                return true
            }
            return false
        }

        /// Darwin ps TIME is total minutes:seconds.hundredths, including minutes beyond 59.
        static func parse(_ output: String) -> [Int32: (uid: uid_t, ns: Int64)] {
            var result: [Int32: (uid: uid_t, ns: Int64)] = [:]
            for line in output.split(separator: "\n") {
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard cols.count == 3, let pid = Int32(cols[0]), pid > 0, let uid = uid_t(cols[1]) else { continue }
                let parts = cols[2].split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2, let minutes = Int64(parts[0]), (0...150_000_000).contains(minutes) else { continue }
                let sub = parts[1].split(separator: ".", omittingEmptySubsequences: false)
                guard sub.count == 2, sub[0].count == 2, sub[1].count == 2,
                      let seconds = Int64(sub[0]), (0..<60).contains(seconds),
                      let hundredths = Int64(sub[1]), (0..<100).contains(hundredths) else { continue }
                result[pid] = (uid, ((minutes * 60 + seconds) * 100 + hundredths) * 10_000_000)
            }
            return result
        }

        static func read(_ services: [Entry]) -> String {
            guard !services.isEmpty else { return "" }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/ps")
            process.arguments = ["-p", services.map { String($0.pid) }.joined(separator: ","), "-o", "pid=,uid=,time="]
            process.environment = ["LC_ALL": "C"]
            let output = Pipe()
            let reader = output.fileHandleForReading
            defer { try? reader.close() }
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return "" }
            let data = (try? reader.readToEnd()) ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return "" }
            return String(decoding: data, as: UTF8.self)
        }

        mutating func sample(entries: [Entry], uid: uid_t, startMicros: Int64,
                             maxDelta: Int64? = nil,
                             read: ([Entry]) -> String = Self.read) -> [String: Int64] {
            let services = entries.filter { Self.isService($0, uid: uid) }
            let times = Self.parse(read(services))
            var next: [Int32: Reading] = [:]
            var totals: [String: Int64] = [:]
            for e in services {
                guard let t = times[e.pid], t.uid == e.uid else { continue }
                next[e.pid] = Reading(created: e.created, uid: e.uid, ns: t.ns)
                let rawDelta: Int64
                if let old = previous[e.pid], old.created == e.created, old.uid == e.uid {
                    rawDelta = t.ns - old.ns
                } else if let start = previousStart, e.created >= start, e.created <= startMicros {
                    // A newly spawned indexer can have used substantial CPU before its first sample.
                    rawDelta = t.ns
                } else {
                    continue
                }
                guard rawDelta > 0 else { continue }
                let delta = maxDelta.map { $0 > 0 ? min($0, rawDelta) : 0 } ?? rawDelta
                guard delta > 0 else { continue }
                let name = Self.isSpotlightServiceName(e.name) ? "Spotlight" : e.name
                totals[name, default: 0] += delta
            }
            previous = next
            previousStart = times.isEmpty ? nil : startMicros
            return totals
        }
    }

    /// Per-process deltas and child-reap deduplication. Rank the latest interval only.
    /// Keep the two-interval window for M6 telemetry independent of the displayed ranking.
    struct Accountant {
        var capacity: Int64 = 0
        var elapsedWindow = [UInt64](repeating: 0, count: CpuTopSampler.window)
        var slot = 0
        var tracked: [Int32: Tracked] = [:]
        var lastAt: UInt64 = 0
        var lastSampleAbs: UInt64 = 0
        var deferredReapCredit: [ProcKey: UInt64] = [:]
        var hasReading = false
        var lastTickUsedByPid: [Int32: Int64] = [:]

        mutating func reset() {
            capacity = 0
            elapsedWindow = [UInt64](repeating: 0, count: CpuTopSampler.window)
            slot = 0
            tracked = [:]
            lastAt = 0
            lastSampleAbs = 0
            deferredReapCredit = [:]
            hasReading = false
            lastTickUsedByPid = [:]
        }

        struct IngestResult {
            var hasDelta: Bool
            var procs: [CpuTop.Proc]
            var sccacheRunning: Bool
        }

        /// Topological parent-before-child ordering (memoized depth, cycle-guarded max 64 hops, stable sort).
        /// Guarantees every parent `P` has `rusageV6` sampled BEFORE any descendant `Q`, making it impossible for
        /// `P` to include `Q`'s reaped CPU and `Q` to also return a live `rusageV6` reading on the same tick.
        static func sortParentBeforeChild(_ entries: [Entry]) -> [Entry] {
            guard entries.count > 1 else { return entries }
            var parentByPid: [Int32: Int32] = [:]
            parentByPid.reserveCapacity(entries.count)
            for e in entries { parentByPid[e.pid] = e.parent }
            var depthMemo: [Int32: Int] = [:]
            depthMemo.reserveCapacity(entries.count)

            func depth(_ pid: Int32) -> Int {
                if let known = depthMemo[pid] { return known }
                var chain: [Int32] = []
                var cur = pid
                var visited: Set<Int32> = [pid]
                var baseDepth = 0
                for _ in 0..<64 {
                    guard let ppid = parentByPid[cur], ppid > 1, ppid != cur,
                          parentByPid[ppid] != nil else {
                        break
                    }
                    if let known = depthMemo[ppid] {
                        baseDepth = known + 1
                        break
                    }
                    if !visited.insert(ppid).inserted {
                        break
                    }
                    chain.append(cur)
                    cur = ppid
                }
                if chain.isEmpty {
                    depthMemo[pid] = baseDepth
                    return baseDepth
                }
                var d = baseDepth
                depthMemo[cur] = d
                for node in chain.reversed() {
                    d += 1
                    depthMemo[node] = d
                }
                return d
            }

            let depths = entries.map { depth($0.pid) }
            return entries.indices.sorted { a, b in
                let da = depths[a]
                let db = depths[b]
                return da != db ? da < db : a < b
            }.map { entries[$0] }
        }

        mutating func ingest(atNs: UInt64, sampleStartAbs: UInt64, uid: uid_t, activeProcessorCount: Int,
                             timebase: mach_timebase_info_data_t, entries: [Entry],
                             rusageOf: (Int32) -> RusageResult,
                             isZombieNow: (Int32) -> Bool = { _ in false },
                             resolveNew: (Entry) -> (path: String, session: String?, paseoAgent: String?)) -> IngestResult {
            slot = (slot + 1) % CpuTopSampler.window
            let orderedEntries = Self.sortParentBeforeChild(entries)
            var procs: [CpuTop.Proc] = []
            procs.reserveCapacity(orderedEntries.count)
            var seen = Set<Int32>(minimumCapacity: orderedEntries.count)
            var sccacheRunning = false

            struct GoneEntry {
                var pid: Int32
                var old: Tracked
                var midLoopExit: Bool
            }
            struct AliveDelta {
                var procIndex: Int
                var pid: Int32
                var created: Int64
                var deltaSelf: UInt64
                var deltaChildRaw: UInt64
            }

            var goneTracked: [GoneEntry] = []
            var aliveDeltas: [AliveDelta] = []

            func keepTrackedZeroDelta(pid: Int32, entry: Entry) {
                if var t = tracked[pid], t.created == entry.created {
                    t.parent = entry.parent
                    t.recent[slot] = 0
                    t.recentBg[slot] = 0
                    t.recentUtil[slot] = 0
                    t.recentPtime[slot] = 0
                    t.recentRunnable[slot] = 0
                    t.recentPageWait[slot] = 0
                    t.recentLogicalWrites[slot] = 0
                    tracked[pid] = t
                    if CpuTop.asciiLowercased(CpuTop.executableName(for: t.path)) == "sccache" { sccacheRunning = true }
                    let cachedPaseo = t.paseoAgent.flatMap { $0.isEmpty ? nil : $0 }
                    procs.append(CpuTop.Proc(pid: pid, parent: entry.parent, path: t.path, created: t.created, used: 0,
                                             session: t.session, paseoAgent: cachedPaseo))
                } else {
                    procs.append(CpuTop.Proc(pid: pid, parent: entry.parent, path: entry.name, created: entry.created, used: -1))
                }
            }

            for entry in orderedEntries {
                let pid = entry.pid
                seen.insert(pid)

                // PID reuse or ownership change: retire the old tracked instance first.
                if let old = tracked[pid], old.created != entry.created || entry.uid != uid || pid <= 1 {
                    goneTracked.append(GoneEntry(pid: pid, old: old, midLoopExit: false))
                    tracked.removeValue(forKey: pid)
                }

                guard pid > 1, entry.uid == uid else {
                    procs.append(CpuTop.Proc(pid: pid, parent: entry.parent, path: entry.name, created: entry.created, used: -1))
                    continue
                }

                // Keep zombies in `tracked` until reaped so their previously counted CPU cancels out parent reap delta.
                if entry.isZombie {
                    keepTrackedZeroDelta(pid: pid, entry: entry)
                    continue
                }

                let v6: V6Reading
                switch rusageOf(pid) {
                case .ok(let reading):
                    v6 = reading
                case .error:
                    // Non-ESRCH error (e.g., EPERM): NEVER treat as exited; preserve tracked state with 0 delta.
                    keepTrackedZeroDelta(pid: pid, entry: entry)
                    continue
                case .notFound:
                    // ESRCH mid-loop: if the process is currently an unreaped zombie, keep it in `tracked`
                    // untouched so it neither expires prematurely nor eats sibling short-child CPU.
                    if isZombieNow(pid) {
                        keepTrackedZeroDelta(pid: pid, entry: entry)
                        continue
                    }
                    // Truly reaped mid-loop (`waitpid` completed): retire & allow 1-tick deferred reap reconciliation.
                    if let old = tracked.removeValue(forKey: pid) {
                        goneTracked.append(GoneEntry(pid: pid, old: old, midLoopExit: true))
                    }
                    procs.append(CpuTop.Proc(pid: pid, parent: entry.parent, path: entry.name, created: entry.created, used: -1))
                    continue
                }

                if var t = tracked[pid], t.created == entry.created {
                    let deltaSelf = v6.cpuNs > t.cpu ? v6.cpuNs - t.cpu : 0
                    let deltaChildRaw = v6.childCpuNs > t.childCpu ? v6.childCpuNs - t.childCpu : 0
                    t.parent = entry.parent
                    t.recent[slot] = Int64(deltaSelf)
                    t.recentBg[slot] = v6.bgNs > t.bgNs ? v6.bgNs - t.bgNs : 0
                    t.recentUtil[slot] = v6.utilNs > t.utilNs ? v6.utilNs - t.utilNs : 0
                    t.recentPtime[slot] = v6.ptimeNs > t.ptimeNs ? v6.ptimeNs - t.ptimeNs : 0
                    t.recentRunnable[slot] = CpuTopSampler.machTicksToNs(
                        CpuTopSampler.clampedSignedMachDelta(v6.runnableRaw, t.runnableRaw), timebase: timebase)
                    t.recentPageWait[slot] = v6.pageWaitNs > t.pageWaitNs ? v6.pageWaitNs - t.pageWaitNs : 0
                    t.recentLogicalWrites[slot] = v6.logicalWrites > t.logicalWrites ? v6.logicalWrites - t.logicalWrites : 0
                    t.cpu = v6.cpuNs
                    t.childCpu = v6.childCpuNs
                    t.bgNs = v6.bgNs
                    t.utilNs = v6.utilNs
                    t.ptimeNs = v6.ptimeNs
                    t.runnableRaw = v6.runnableRaw
                    t.pageWaitNs = v6.pageWaitNs
                    t.logicalWrites = v6.logicalWrites
                    tracked[pid] = t
                    if CpuTop.asciiLowercased(CpuTop.executableName(for: t.path)) == "sccache" { sccacheRunning = true }
                    let idx = procs.count
                    let cachedPaseo = t.paseoAgent.flatMap { $0.isEmpty ? nil : $0 }
                    procs.append(CpuTop.Proc(pid: pid, parent: entry.parent, path: t.path, created: t.created, used: 0,
                                             session: t.session, paseoAgent: cachedPaseo))
                    aliveDeltas.append(AliveDelta(procIndex: idx, pid: pid, created: t.created,
                                                  deltaSelf: deltaSelf, deltaChildRaw: deltaChildRaw))
                    continue
                }

                // Newly seen process: credit cumulative CPU only if strictly born since previous sample start.
                let (path, session, initialPaseo) = resolveNew(entry)
                if CpuTop.asciiLowercased(CpuTop.executableName(for: path)) == "sccache" { sccacheRunning = true }
                let bornSinceLast = lastSampleAbs != 0 && v6.startAbstime >= lastSampleAbs
                let deltaSelf: UInt64 = bornSinceLast ? v6.cpuNs : 0
                let deltaChildRaw: UInt64 = bornSinceLast ? v6.childCpuNs : 0
                var t = Tracked(parent: entry.parent, created: entry.created, cpu: v6.cpuNs, childCpu: v6.childCpuNs,
                                bgNs: v6.bgNs, utilNs: v6.utilNs, ptimeNs: v6.ptimeNs, runnableRaw: v6.runnableRaw,
                                pageWaitNs: v6.pageWaitNs, logicalWrites: v6.logicalWrites, path: path, session: session,
                                paseoAgent: initialPaseo)
                if bornSinceLast {
                    t.recent[slot] = Int64(deltaSelf)
                    t.recentBg[slot] = v6.bgNs
                    t.recentUtil[slot] = v6.utilNs
                    t.recentPtime[slot] = v6.ptimeNs
                    t.recentRunnable[slot] = CpuTopSampler.machTicksToNs(
                        CpuTopSampler.clampedSignedMachDelta(v6.runnableRaw, 0), timebase: timebase)
                    t.recentPageWait[slot] = v6.pageWaitNs
                    t.recentLogicalWrites[slot] = v6.logicalWrites
                }
                tracked[pid] = t
                let idx = procs.count
                let cachedPaseo = initialPaseo.flatMap { $0.isEmpty ? nil : $0 }
                procs.append(CpuTop.Proc(pid: pid, parent: entry.parent, path: path, created: entry.created,
                                         used: bornSinceLast ? 0 : -1, session: session, paseoAgent: cachedPaseo))
                aliveDeltas.append(AliveDelta(procIndex: idx, pid: pid, created: entry.created,
                                              deltaSelf: deltaSelf, deltaChildRaw: deltaChildRaw))
            }

            // Processes absent from `seen` have exited and been reaped (or reparented and reaped).
            for gonePid in Array(tracked.keys) where !seen.contains(gonePid) {
                if let old = tracked.removeValue(forKey: gonePid) {
                    goneTracked.append(GoneEntry(pid: gonePid, old: old, midLoopExit: false))
                }
            }

            let prevAt = lastAt
            lastAt = atNs
            lastSampleAbs = sampleStartAbs
            guard prevAt != 0 else {
                deferredReapCredit = [:]
                lastTickUsedByPid = [:]
                return IngestResult(hasDelta: false, procs: procs, sccacheRunning: sccacheRunning)
            }

            hasReading = true
            let elapsed = atNs > prevAt ? atNs - prevAt : 0
            let slotCapacity = Int64(elapsed) * Int64(max(1, activeProcessorCount))
            elapsedWindow[slot] = elapsed
            capacity = slotCapacity

            // Walk dead processes upward through `goneByPid` to credit their nearest alive ancestor in `tracked`.
            var goneByPid: [Int32: GoneEntry] = [:]
            goneByPid.reserveCapacity(goneTracked.count)
            for item in goneTracked { goneByPid[item.pid] = item }

            var sameTickNormalCredit: [Int32: UInt64] = [:]
            var sameTickMidLoopCredit: [Int32: UInt64] = [:]
            for item in goneTracked {
                var curParent = item.old.parent
                var curCreated = item.old.created
                var visited: Set<Int32> = [item.pid]
                var chainMidLoop = item.midLoopExit
                for _ in 0..<64 {
                    guard curParent > 1, visited.insert(curParent).inserted else { break }
                    if let goneParent = goneByPid[curParent] {
                        if goneParent.old.created > curCreated && curCreated > 0 { break }
                        chainMidLoop = chainMidLoop || goneParent.midLoopExit
                        curCreated = goneParent.old.created
                        curParent = goneParent.old.parent
                        continue
                    }
                    if let aliveAncestor = tracked[curParent] {
                        if aliveAncestor.created > curCreated && curCreated > 0 { break }
                        let credit = item.old.cpu &+ item.old.childCpu
                        if chainMidLoop {
                            sameTickMidLoopCredit[curParent, default: 0] &+= credit
                        } else {
                            sameTickNormalCredit[curParent, default: 0] &+= credit
                        }
                        break
                    }
                    break
                }
            }

            var nextDeferredReapCredit: [ProcKey: UInt64] = [:]
            var tickUsedMap: [Int32: Int64] = [:]
            tickUsedMap.reserveCapacity(aliveDeltas.count)
            for alive in aliveDeltas {
                let proc = procs[alive.procIndex]
                let key = ProcKey(pid: alive.pid, created: alive.created)
                let prevDeferred = deferredReapCredit[key] ?? 0
                let normalCredit = sameTickNormalCredit[alive.pid] ?? 0
                let midLoopCredit = sameTickMidLoopCredit[alive.pid] ?? 0
                let totalCredit = prevDeferred &+ normalCredit &+ midLoopCredit

                // Multi-session container reap guard: Paseo UI/Daemon/Supervisor and system roots never absorb
                // reaped child CPU (so exited agent sessions never cause false spikes on "Paseo · 앱").
                let isMultiSessionContainer = CpuTop.paseoLauncher.matches(proc) || CpuTop.isRoot(proc)
                let netDeltaChild: UInt64
                if isMultiSessionContainer {
                    netDeltaChild = 0
                } else {
                    netDeltaChild = alive.deltaChildRaw > totalCredit ? alive.deltaChildRaw - totalCredit : 0
                    if midLoopCredit > 0 {
                        let consumedByNormalAndPrev = min(alive.deltaChildRaw, prevDeferred &+ normalCredit)
                        let remainingDelta = alive.deltaChildRaw - consumedByNormalAndPrev
                        if midLoopCredit > remainingDelta {
                            nextDeferredReapCredit[key] = midLoopCredit - remainingDelta
                        }
                    }
                }

                let rawUsed = alive.deltaSelf &+ netDeltaChild
                let tickUsed: Int64 = slotCapacity > 0 ? Int64(min(UInt64(slotCapacity), rawUsed)) : 0
                procs[alive.procIndex].used = tickUsed
                tickUsedMap[alive.pid] = tickUsed
            }
            deferredReapCredit = nextDeferredReapCredit
            lastTickUsedByPid = tickUsedMap
            return IngestResult(hasDelta: true, procs: procs, sccacheRunning: sccacheRunning)
        }

        mutating func rankGroups(procs: [CpuTop.Proc], byPid: [Int32: CpuTop.Proc],
                                 titleOf: (String) -> String?,
                                 codexThreadOf: (CpuTop.Proc, [Int32: CpuTop.Proc], inout [Int32: Tracked]) -> String?,
                                 paseoAgentOf: ((String) -> CpuTop.PaseoAgentInfo?)?,
                                 systemCPU: [String: Int64] = [:],
                                 count: Int = CpuTop.rowCount,
                                 minPercent: Int = CpuTop.minDisplayedPercent) -> [CpuTop.TopRow] {
            guard capacity > 0, count > 0 else { return [] }
            struct TickGroup {
                var used: Int64
                var session: String?
                var paseoAgent: String?
                var heaviest: CpuTop.Proc
            }
            var tickOrder: [String] = []
            var tickGroups: [String: TickGroup] = [:]
            var services = systemCPU
            for p in procs where p.used > 0 && !CpuTop.isSystem(p.pid) {
                if SystemCPU.isSpotlightUserProcess(p) {
                    services["Spotlight", default: 0] += p.used
                    continue
                }
                let (key, _, session, paseoAgent) = CpuTop.groupOf(p, byPid)
                if var g = tickGroups[key] {
                    g.used += p.used
                    if g.session == nil, let session { g.session = session }
                    if g.paseoAgent == nil || g.paseoAgent == "", let paseoAgent, !paseoAgent.isEmpty { g.paseoAgent = paseoAgent }
                    if p.used > g.heaviest.used { g.heaviest = p }
                    tickGroups[key] = g
                } else {
                    tickOrder.append(key)
                    tickGroups[key] = TickGroup(used: p.used, session: session, paseoAgent: paseoAgent, heaviest: p)
                }
            }

            // Merge by unrounded time before applying the shared threshold and row limit.
            var candidates = tickOrder.map { (name: $0, used: tickGroups[$0]!.used, service: false) }
            for name in services.keys.sorted() {
                candidates.append((name, services[name]!, true))
            }
            candidates.sort { $0.used > $1.used }
            return candidates.prefix(count).compactMap { candidate in
                let percent = CpuTop.roundedPercent(used: candidate.used, capacity: capacity)
                guard percent >= minPercent else { return nil }
                if candidate.service {
                    return CpuTop.TopRow("\(percent)% \(candidate.name)",
                                         programIcon: candidate.name == "Spotlight" ? .builtIn(.spotlight) : nil)
                }
                let group = tickGroups[candidate.name]!
                let p = group.heaviest
                let ranked = CpuTop.formatRanked(
                    percent: percent, heaviest: p, session: group.session, paseoAgent: group.paseoAgent,
                    rawLauncher: CpuTop.startedBy(p, byPid), titleOf: titleOf,
                    codexThread: { codexThreadOf(p, byPid, &tracked) }, paseoAgentOf: paseoAgentOf
                )
                return ranked.topRow
            }
        }
    }

    static let window = 2
    private var accountant = Accountant()
    private var systemCPU = SystemCPU()
    private let uid = getuid()
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// True once the first real delta tick completes (`lastAt != 0`); reset to false in `forget()`.
    public private(set) var hasReading = false

    /// Test helper: single-tick accounted CPU ns (self + netDeltaChild) for `pid` from the latest tick.
    func lastTickUsed(for pid: Int32) -> Int64 { accountant.lastTickUsedByPid[pid] ?? 0 }

    /// Latest M6 per-process V6 QoS/write/page-wait telemetry computed on the same `KERN_PROC_ALL` + `RUSAGE_INFO_V6` pass.
    public private(set) var lastM6Telemetry = M6ProcessQoSSnapshot()

    /// Claude session id → its title; Codex thread id → its title; Paseo agent id → its title and provider
    /// (each the sampler's own reader: it runs off the main thread).
    public var claudeTitleOf: (String) -> String?
    public var codexTitleOf: (String) -> String?
    public var paseoAgentOf: (String) -> CpuTop.PaseoAgentInfo?
    /// Where the Claude mod reports `{pid, sessionId}`; read again every 30 s.
    public var bridgeFolder: URL
    private var sessionPids: [Int32: String] = [:]
    private var sessionPidsAt: Date = .distantPast

    public init(claudeTitleOf: @escaping (String) -> String? = { _ in nil },
                codexTitleOf: @escaping (String) -> String? = { _ in nil },
                paseoAgentOf: @escaping (String) -> CpuTop.PaseoAgentInfo? = { _ in nil },
                bridgeFolder: URL = ClaudeCacheBridge.defaultFolder) {
        self.claudeTitleOf = claudeTitleOf; self.codexTitleOf = codexTitleOf
        self.paseoAgentOf = paseoAgentOf; self.bridgeFolder = bridgeFolder
    }

    /// Drops everything kept (the meters were switched off).
    public func forget() {
        accountant.reset()
        systemCPU = SystemCPU()
        hasReading = false
        lastM6Telemetry = M6ProcessQoSSnapshot()
    }

    /// The lines now, the busiest first; empty on the first call or when no group exceeds 3%.
    public func sample() -> [CpuTop.TopRow] {
        let sampleStartAbs = mach_absolute_time()
        let at = DispatchTime.now().uptimeNanoseconds
        let startMicros = Int64(Date().timeIntervalSince1970 * 1_000_000)
        let entries = Self.snapshot()
        let ingested = accountant.ingest(
            atNs: at,
            sampleStartAbs: sampleStartAbs,
            uid: uid,
            activeProcessorCount: ProcessInfo.processInfo.activeProcessorCount,
            timebase: timebase,
            entries: entries,
            rusageOf: { Self.rusageV6Result($0, timebase: timebase) },
            isZombieNow: { Self.isProcessZombie($0) },
            resolveNew: { entry in
                let path = Self.path(entry.pid) ?? entry.name
                var session: String?
                if CpuTop.asciiLowercased(CpuTop.executableName(for: path)) == "claude", let line = Self.commandLine(entry.pid) {
                    session = CpuTop.sessionOf(line)
                }
                return (path, session, nil)
            }
        )
        let services = systemCPU.sample(
            entries: entries, uid: uid, startMicros: startMicros,
            maxDelta: ingested.hasDelta ? accountant.capacity : nil
        )
        var procs = ingested.procs
        // A session without an id on its command line: its mod names its process in its report.
        if procs.contains(where: { $0.session == "" }) {
            let named = namedSessions()
            for i in procs.indices where procs[i].session == "" { if let id = named[procs[i].pid] { procs[i].session = id } }
        }
        // Paseo agents (direct children of Paseo, or CLI agent launchers spawned by a Paseo daemon): read PASEO_AGENT_ID
        // once per PID so each agent and its worker subtree splits cleanly from Paseo's UI/daemon and sibling agents.
        let byPidInitial = CpuTop.index(procs)
        for i in procs.indices {
            let p = procs[i]
            guard p.pid > 1, accountant.tracked[p.pid] != nil, !CpuTop.paseoLauncher.matches(p) else { continue }
            let underPaseo = byPidInitial[p.parent].map { CpuTop.paseoLauncher.matches($0) } == true
            let cliLauncher = p.appPath == nil && CpuTop.launcherOf(p) != nil
            guard underPaseo || cliLauncher else { continue }
            let id = environment(p.pid, name: CpuTop.paseoAgentName, keyPath: \.paseoAgent)
            if !id.isEmpty { procs[i].paseoAgent = id }
        }
        // Work whose parents no longer lead to a session or Paseo agent: the id it inherited, read once per process,
        // only for such a group's head and its busiest process.
        for (head, busiest) in CpuTop.orphans(procs) {
            let ownPaseo = environment(head, name: CpuTop.paseoAgentName, keyPath: \.paseoAgent)
            let paseo = ownPaseo.isEmpty ? environment(busiest, name: CpuTop.paseoAgentName, keyPath: \.paseoAgent) : ownPaseo
            let ownSession = environment(head, name: CpuTop.sessionName, keyPath: \.environment)
            let session = ownSession.isEmpty ? environment(busiest, name: CpuTop.sessionName, keyPath: \.environment) : ownSession
            guard !paseo.isEmpty || !session.isEmpty, let i = procs.firstIndex(where: { $0.pid == head }) else { continue }
            if !paseo.isEmpty { procs[i].paseoAgent = paseo }
            if !session.isEmpty { procs[i].session = session }
        }

        hasReading = accountant.hasReading
        guard ingested.hasDelta else {
            lastM6Telemetry = M6ProcessQoSSnapshot(available: false, grade: .unobservable,
                                                   sccacheRunning: ingested.sccacheRunning, timestamp: Date())
            return []
        }

        let byPid = CpuTop.index(procs)
        lastM6Telemetry = computeM6Telemetry(procs: procs, byPid: byPid,
                                             windowNs: accountant.elapsedWindow.reduce(0, +),
                                             sccacheRunning: ingested.sccacheRunning)
        return accountant.rankGroups(
            procs: procs,
            byPid: byPid,
            titleOf: claudeTitleOf,
            codexThreadOf: { [codexTitleOf] proc, pidMap, tracked in
                Self.codexThread(proc, pidMap, tracked: &tracked, codexTitleOf: codexTitleOf)
            },
            paseoAgentOf: paseoAgentOf, systemCPU: services
        )
    }

    private func computeM6Telemetry(procs: [CpuTop.Proc], byPid: [Int32: CpuTop.Proc],
                                    windowNs: UInt64, sccacheRunning: Bool) -> M6ProcessQoSSnapshot {
        let minActiveCpuNs = UInt64(Double(windowNs) * 0.05)
        var activeWorkerCount = 0
        var totalActiveCpuNs: UInt64 = 0
        var bgCpuNs: UInt64 = 0
        var utilityCpuNs: UInt64 = 0
        var maxWorkerBgShare = 0.0
        var maxWorkerUtilityShare = 0.0
        var ptimeNs: UInt64 = 0
        var runnableTimeNs: UInt64 = 0
        var pageWaitTimeNs: UInt64 = 0
        var agentLogicalWrites: UInt64 = 0

        var agentCache: [Int32: Bool] = [:]
        for p in procs where p.pid > 1 {
            guard let t = accountant.tracked[p.pid], t.created == p.created else { continue }
            pageWaitTimeNs &+= t.recentPageWait.reduce(0, &+)
            let procWrites = t.recentLogicalWrites.reduce(0, &+)
            let procCpu = UInt64(max(0, t.recent.reduce(0, +)))
            let isActive = (windowNs > 0 && procCpu > minActiveCpuNs)
            guard procWrites > 0 || isActive else { continue }
            let inAgent = Self.isInAgentSubtree(p, byPid: byPid, cache: &agentCache)
            if procWrites > 0 && inAgent {
                agentLogicalWrites &+= procWrites
            }
            guard isActive else { continue }
            guard !Self.isExcludedUIRenderer(path: t.path) else { continue }
            // M08: restrict QoS active worker tracking to agent subtrees or known local compute CLI worker binaries
            let exe = CpuTop.asciiLowercased(CpuTop.executableName(for: t.path))
            guard inAgent || Self.isComputeWorkerBinary(exe) else { continue }
            let procBg = t.recentBg.reduce(0, &+)
            let procUtil = t.recentUtil.reduce(0, &+)
            activeWorkerCount += 1
            totalActiveCpuNs &+= procCpu
            bgCpuNs &+= procBg
            utilityCpuNs &+= procUtil
            ptimeNs &+= t.recentPtime.reduce(0, &+)
            runnableTimeNs &+= t.recentRunnable.reduce(0, &+)
            let shareBg = min(1.0, Double(procBg) / Double(procCpu))
            let shareUtil = min(1.0, Double(procUtil) / Double(procCpu))
            if shareBg > maxWorkerBgShare { maxWorkerBgShare = shareBg }
            if shareUtil > maxWorkerUtilityShare { maxWorkerUtilityShare = shareUtil }
        }

        let aggBgShare = totalActiveCpuNs > 0 ? min(1.0, Double(bgCpuNs) / Double(totalActiveCpuNs)) : 0
        let aggUtilShare = totalActiveCpuNs > 0 ? min(1.0, Double(utilityCpuNs) / Double(totalActiveCpuNs)) : 0
        return M6ProcessQoSSnapshot(
            available: windowNs > 0,
            grade: windowNs > 0 ? .verifiedDerived : .unobservable,
            activeWorkerCount: activeWorkerCount,
            totalActiveCpuNs: totalActiveCpuNs,
            bgCpuNs: bgCpuNs,
            utilityCpuNs: utilityCpuNs,
            bgShare: aggBgShare,
            utilityShare: aggUtilShare,
            maxWorkerBgShare: maxWorkerBgShare,
            maxWorkerUtilityShare: maxWorkerUtilityShare,
            ptimeNs: ptimeNs,
            runnableTimeNs: runnableTimeNs,
            pageWaitTimeNs: pageWaitTimeNs,
            agentSubtreeLogicalWriteBytes: agentLogicalWrites,
            sccacheRunning: sccacheRunning,
            windowSeconds: Double(windowNs) / 1_000_000_000.0,
            timestamp: Date()
        )
    }

    /// The Codex thread whose shell started the process: CODEX_THREAD_ID from it, else from its parents up to the
    /// Codex program; its title, else the id's start.
    private static func codexThread(_ busiest: CpuTop.Proc, _ byPid: [Int32: CpuTop.Proc],
                                    tracked: inout [Int32: Tracked],
                                    codexTitleOf: (String) -> String?) -> String? {
        var node = busiest
        for _ in 0..<16 where CpuTop.launcherOf(node) == nil {
            let id = environment(node.pid, name: CpuTop.codexThreadName, keyPath: \.codexThread, in: &tracked)
            if !id.isEmpty {
                if let title = codexTitleOf(id), !title.isEmpty { return title }
                return String(id.prefix(8))
            }
            guard node.parent != node.pid, let parent = byPid[node.parent] else { break }
            node = parent
        }
        return nil
    }

    private static func environment(_ pid: Int32, name: [UInt8], keyPath: WritableKeyPath<Tracked, String?>,
                                    in tracked: inout [Int32: Tracked]) -> String {
        guard var t = tracked[pid] else { return "" }
        if let known = t[keyPath: keyPath] { return known }
        let found = Self.environmentID(pid, name: name) ?? ""
        t[keyPath: keyPath] = found
        tracked[pid] = t
        return found
    }

    private func environment(_ pid: Int32, name: [UInt8], keyPath: WritableKeyPath<Tracked, String?>) -> String {
        Self.environment(pid, name: name, keyPath: keyPath, in: &accountant.tracked)
    }

    private func namedSessions() -> [Int32: String] {
        let now = Date()
        if now.timeIntervalSince(sessionPidsAt) >= 30 {
            sessionPidsAt = now
            sessionPids = CpuTop.readSessionPids(folder: bridgeFolder, now: now)
        }
        return sessionPids
    }

    // MARK: reading macOS

    struct Entry {
        var pid: Int32
        var parent: Int32
        var uid: uid_t
        var created: Int64
        var name: String
        var isZombie: Bool = false
    }

    static func snapshot() -> [Entry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var entries = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 16)
        size = entries.count * stride
        guard sysctl(&mib, 3, &entries, &size, nil, 0) == 0 else { return [] }
        return entries.prefix(size / stride).map { kp in
            var comm = kp.kp_proc.p_comm
            let name = withUnsafeBytes(of: &comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let start = kp.kp_proc.p_starttime
            return Entry(pid: kp.kp_proc.p_pid, parent: kp.kp_eproc.e_ppid, uid: kp.kp_eproc.e_ucred.cr_uid,
                         created: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec), name: name,
                         isZombie: Int32(kp.kp_proc.p_stat) == SZOMB)
        }
    }

    static func machTicksToNs(_ ticks: UInt64, timebase: mach_timebase_info_data_t) -> UInt64 {
        let denom = UInt64(timebase.denom)
        let numer = UInt64(timebase.numer)
        guard denom != 0 else { return ticks }
        if numer == denom { return ticks }
        return (ticks / denom) * numer + (ticks % denom) * numer / denom
    }

    /// Clamped signed difference so `ri_runnable_time` never suffers unsigned underflow.
    static func clampedSignedMachDelta(_ current: UInt64, _ previous: UInt64) -> UInt64 {
        let cur = Int64(bitPattern: current)
        let prev = Int64(bitPattern: previous)
        guard cur >= 0, prev >= 0, cur > prev else { return 0 }
        return UInt64(cur - prev)
    }

    static let computeWorkerBinaries: Set<String> = [
        "python", "python3", "cargo", "rustc", "swiftc", "swift-frontend", "clang", "cc", "ld",
        "node", "bun", "rg", "fd", "duckdb", "parallel", "ffmpeg", "zstd", "pigz",
        "make", "ninja", "cmake", "m6-run", "sccache", "taskpolicy",
    ]

    static func isComputeWorkerBinary(_ exeLower: String) -> Bool {
        if computeWorkerBinaries.contains(exeLower) { return true }
        if exeLower.hasPrefix("python3.") { return true }
        return false
    }

    static let nonWorkerSystemComms: Set<String> = [
        "windowserver", "loginwindow", "finder", "dock", "controlcenter", "systemuiserver",
        "cfprefsd", "distnoted", "usereventagent", "notificationcenter", "spotlight",
        "coreservicesuiagent", "launchd", "kernel_task", "mds", "mds_stores", "mdworker",
        "mdworker_shared", "bird", "cloudd", "nsurlsessiond", "trustd", "secd", "iconservicesagent",
        "fontd", "pbs", "lsd", "usernoted", "wallpaperagent", "screencaptureui",
    ]

    static func isSkippedNonWorkerComm(_ comm: String) -> Bool {
        if comm.contains("Helper (Renderer)") || comm.contains("Helper (GPU)") { return true }
        let lower = CpuTop.asciiLowercased(comm)
        if nonWorkerSystemComms.contains(lower) { return true }
        if lower.hasPrefix("mds") || lower.hasPrefix("mdworker") { return true }
        return false
    }

    static func isExcludedUIRenderer(path: String) -> Bool {
        if path.contains("Helper (Renderer)") || path.contains("Helper (GPU)")
            || path.contains("helper (renderer)") || path.contains("helper (gpu)") {
            return true
        }
        let exe = CpuTop.asciiLowercased(CpuTop.executableName(for: path))
        return exe == "windowserver" || exe == "loginwindow" || exe == "launchd" || exe == "kernel_task"
    }

    static func isInAgentSubtree(_ p: CpuTop.Proc, byPid: [Int32: CpuTop.Proc], cache: inout [Int32: Bool]) -> Bool {
        if let cached = cache[p.pid] { return cached }
        var chain: [Int32] = []
        var node = p
        var visited: Set<Int32> = [node.pid]
        var result = false
        for _ in 0..<32 {
            if let cached = cache[node.pid] {
                result = cached
                break
            }
            chain.append(node.pid)
            let exe = CpuTop.asciiLowercased(node.exe)
            if exe == "m6-run" || CpuTop.launcherOf(node) != nil {
                result = true
                break
            }
            guard let parent = byPid[node.parent], parent.pid > 1, visited.insert(parent.pid).inserted else {
                break
            }
            node = parent
        }
        for pid in chain { cache[pid] = result }
        return result
    }

    static func isInAgentSubtree(_ p: CpuTop.Proc, byPid: [Int32: CpuTop.Proc]) -> Bool {
        var cache: [Int32: Bool] = [:]
        return isInAgentSubtree(p, byPid: byPid, cache: &cache)
    }

    /// Reads `RUSAGE_INFO_V6` for one process, distinguishing `ESRCH` (`.notFound`) from `EPERM`/other errors.
    static func rusageV6Result(_ pid: Int32, timebase: mach_timebase_info_data_t) -> RusageResult {
        var info = rusage_info_v6()
        errno = 0
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        if status != 0 {
            let err = errno
            return err == ESRCH ? .notFound : .error(err)
        }
        return .ok(V6Reading(
            cpuNs: machTicksToNs(info.ri_user_time &+ info.ri_system_time, timebase: timebase),
            childCpuNs: machTicksToNs(info.ri_child_user_time &+ info.ri_child_system_time, timebase: timebase),
            startAbstime: info.ri_proc_start_abstime,
            bgNs: machTicksToNs(info.ri_cpu_time_qos_background, timebase: timebase),
            utilNs: machTicksToNs(info.ri_cpu_time_qos_utility, timebase: timebase),
            ptimeNs: machTicksToNs(info.ri_user_ptime, timebase: timebase),
            runnableRaw: info.ri_runnable_time,
            pageWaitNs: machTicksToNs(info.ri_page_wait_time_mach, timebase: timebase),
            logicalWrites: info.ri_logical_writes
        ))
    }

    /// Reads `RUSAGE_INFO_V6` for one process; nil for another user's process (`EPERM`) or one that is gone.
    static func rusageV6(_ pid: Int32, timebase: mach_timebase_info_data_t) -> V6Reading? {
        if case .ok(let reading) = rusageV6Result(pid, timebase: timebase) { return reading }
        return nil
    }

    /// Returns true if `pid` is currently an unreaped zombie (`pbi_status == SZOMB`).
    static func isProcessZombie(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard ret == size else { return false }
        return info.pbi_status == UInt32(SZOMB)
    }

    static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    /// KERN_PROCARGS2: argc, the program path, padding, the arguments, then the environment, all NUL-separated. The
    /// buffer also holds the environment (tokens among it): it is wiped before it is let go.
    private static func withArguments<T>(_ pid: Int32, _ body: (_ args: [String], _ environment: ArraySlice<UInt8>) -> T?) -> T? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var at = 4
        while at < size, buffer[at] != 0 { at += 1 }   // the program path
        while at < size, buffer[at] == 0 { at += 1 }   // padding
        var args: [String] = []
        while args.count < argc, at < size {
            let start = at
            while at < size, buffer[at] != 0 { at += 1 }
            args.append(String(decoding: buffer[start..<at], as: UTF8.self))
            at += 1
        }
        return body(args, buffer[min(at, size)..<size])
    }

    static func commandLine(_ pid: Int32) -> String? {
        withArguments(pid) { args, _ in args.joined(separator: " ") }
    }

    /// One id-valued variable from a process's environment (searched as bytes for that name alone; nothing else is
    /// turned into text or kept).
    static func environmentID(_ pid: Int32, name: [UInt8]) -> String? {
        withArguments(pid) { _, environment in CpuTop.findID(environment, name) }
    }

    /// Test hook: the session id in a live process's environment.
    public static func sessionFromEnvironment(_ pid: Int32) -> String? { environmentID(pid, name: CpuTop.sessionName) }
    /// Test hook: the Paseo agent id in a live process's environment.
    public static func paseoAgentFromEnvironment(_ pid: Int32) -> String? { environmentID(pid, name: CpuTop.paseoAgentName) }
}

/// Lightweight `RUSAGE_INFO_V6` process telemetry probe for when `cpuMeterEnabled == false`.
/// Reuses `CpuTopSampler`'s V6 helper without reading command lines, environments, or session titles.
/// B01 + M08: single 6s sample span (`window = 1`), persistent `kinfo_proc` buffer, skips known UI/system
/// processes before `proc_pid_rusage(V6)`, and restricts QoS active workers to agent subtrees or CLI workers.
public final class M6ProcessProbe {
    private struct Tracked {
        var parent: Int32
        var created: Int64
        var comm: String
        var resolvedPath: String?
        var skipped: Bool
        var isSccache: Bool
        var cpuNs: UInt64
        var bgNs: UInt64
        var utilNs: UInt64
        var ptimeNs: UInt64
        var runnableRaw: UInt64
        var pageWaitNs: UInt64
        var logicalWrites: UInt64
        var deltaCpu: UInt64 = 0
        var deltaBg: UInt64 = 0
        var deltaUtil: UInt64 = 0
        var deltaPtime: UInt64 = 0
        var deltaRunnable: UInt64 = 0
        var deltaPageWait: UInt64 = 0
        var deltaLogicalWrites: UInt64 = 0
    }

    private var tracked: [Int32: Tracked] = [:]
    private var procBuffer: [kinfo_proc] = []
    private var lastAt: UInt64 = 0
    private let uid = getuid()
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    public init() {}

    public func reset() {
        tracked.removeAll(keepingCapacity: false)
        procBuffer.removeAll(keepingCapacity: false)
        lastAt = 0
    }

    private static func decodeComm(_ kp: kinfo_proc) -> String {
        var comm = kp.kp_proc.p_comm
        return withUnsafeBytes(of: &comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func commEqualsSccache(_ kp: kinfo_proc) -> Bool {
        var comm = kp.kp_proc.p_comm
        return withUnsafeBytes(of: &comm) { raw -> Bool in
            // "sccache\0" = 8 bytes
            guard raw.count >= 8 else { return false }
            return raw[0] == 0x73 && raw[1] == 0x63 && raw[2] == 0x63 && raw[3] == 0x61
                && raw[4] == 0x63 && raw[5] == 0x68 && raw[6] == 0x65 && raw[7] == 0x00
        }
    }

    private func fetchProcBuffer() -> Int {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return 0 }
        let stride = MemoryLayout<kinfo_proc>.stride
        let needed = size / stride + 16
        if procBuffer.count < needed {
            procBuffer = [kinfo_proc](repeating: kinfo_proc(), count: needed)
        }
        size = procBuffer.count * stride
        guard sysctl(&mib, 3, &procBuffer, &size, nil, 0) == 0 else { return 0 }
        return size / stride
    }

    public func sample() -> M6ProcessQoSSnapshot {
        let at = DispatchTime.now().uptimeNanoseconds
        let count = fetchProcBuffer()
        var seen = Set<Int32>(minimumCapacity: min(count, 256))
        var sccacheRunning = false
        var anyCandidate = false

        for i in 0..<count {
            let kp = procBuffer[i]
            let pid = kp.kp_proc.p_pid
            if Self.commEqualsSccache(kp) { sccacheRunning = true }
            guard pid > 1, kp.kp_eproc.e_ucred.cr_uid == uid else { continue }
            seen.insert(pid)

            let start = kp.kp_proc.p_starttime
            let created = Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec)
            let parent = kp.kp_eproc.e_ppid

            if var t = tracked[pid], t.created == created {
                if t.isSccache { sccacheRunning = true }
                if t.skipped {
                    t.parent = parent
                    t.deltaCpu = 0
                    t.deltaLogicalWrites = 0
                    tracked[pid] = t
                    continue
                }
                guard let v6 = CpuTopSampler.rusageV6(pid, timebase: timebase) else { continue }
                t.parent = parent
                t.deltaCpu = v6.cpuNs > t.cpuNs ? v6.cpuNs - t.cpuNs : 0
                t.deltaBg = v6.bgNs > t.bgNs ? v6.bgNs - t.bgNs : 0
                t.deltaUtil = v6.utilNs > t.utilNs ? v6.utilNs - t.utilNs : 0
                t.deltaPtime = v6.ptimeNs > t.ptimeNs ? v6.ptimeNs - t.ptimeNs : 0
                t.deltaRunnable = CpuTopSampler.machTicksToNs(
                    CpuTopSampler.clampedSignedMachDelta(v6.runnableRaw, t.runnableRaw), timebase: timebase)
                t.deltaPageWait = v6.pageWaitNs > t.pageWaitNs ? v6.pageWaitNs - t.pageWaitNs : 0
                t.deltaLogicalWrites = v6.logicalWrites > t.logicalWrites ? v6.logicalWrites - t.logicalWrites : 0
                if t.deltaLogicalWrites > 0 || t.deltaCpu > 0 { anyCandidate = true }
                t.cpuNs = v6.cpuNs
                t.bgNs = v6.bgNs
                t.utilNs = v6.utilNs
                t.ptimeNs = v6.ptimeNs
                t.runnableRaw = v6.runnableRaw
                t.pageWaitNs = v6.pageWaitNs
                t.logicalWrites = v6.logicalWrites
                tracked[pid] = t
                continue
            }

            // First observation of (pid, created): decode p_comm once and cache skip decision
            let name = Self.decodeComm(kp)
            let isScc = (name == "sccache")
            if isScc { sccacheRunning = true }
            let skip = CpuTopSampler.isSkippedNonWorkerComm(name)
            if skip {
                tracked[pid] = Tracked(parent: parent, created: created, comm: name, resolvedPath: nil,
                                       skipped: true, isSccache: isScc,
                                       cpuNs: 0, bgNs: 0, utilNs: 0, ptimeNs: 0, runnableRaw: 0,
                                       pageWaitNs: 0, logicalWrites: 0)
                continue
            }
            guard let v6 = CpuTopSampler.rusageV6(pid, timebase: timebase) else { continue }
            tracked[pid] = Tracked(parent: parent, created: created, comm: name, resolvedPath: nil,
                                   skipped: false, isSccache: isScc,
                                   cpuNs: v6.cpuNs, bgNs: v6.bgNs, utilNs: v6.utilNs,
                                   ptimeNs: v6.ptimeNs, runnableRaw: v6.runnableRaw, pageWaitNs: v6.pageWaitNs,
                                   logicalWrites: v6.logicalWrites)
        }
        for gone in tracked.keys where !seen.contains(gone) { tracked.removeValue(forKey: gone) }

        let last = lastAt
        lastAt = at
        guard last != 0 else {
            return M6ProcessQoSSnapshot(available: false, grade: .unobservable, sccacheRunning: sccacheRunning, timestamp: Date())
        }
        let windowNs = at > last ? at - last : 0
        let minActiveCpuNs = UInt64(Double(windowNs) * 0.05)

        // Lightweight pid -> index map built with ZERO String allocations, only when needed
        var indexByPid: [Int32: Int] = [:]
        if anyCandidate {
            indexByPid.reserveCapacity(count)
            for i in 0..<count {
                indexByPid[procBuffer[i].kp_proc.p_pid] = i
            }
        }
        var agentCache: [Int32: Bool] = [:]

        func inAgentSubtreeLazy(_ startPid: Int32) -> Bool {
            if let cached = agentCache[startPid] { return cached }
            var chain: [Int32] = []
            var curPid = startPid
            var visited: Set<Int32> = [curPid]
            var result = false
            for _ in 0..<32 {
                if let cached = agentCache[curPid] {
                    result = cached
                    break
                }
                chain.append(curPid)
                let pathOrComm: String
                let ppid: Int32
                if let t = tracked[curPid] {
                    pathOrComm = t.resolvedPath ?? t.comm
                    ppid = t.parent
                } else if let idx = indexByPid[curPid] {
                    let kp = procBuffer[idx]
                    pathOrComm = Self.decodeComm(kp)
                    ppid = kp.kp_eproc.e_ppid
                } else {
                    break
                }
                let proc = CpuTop.Proc(pid: curPid, parent: ppid, path: pathOrComm, created: 0, used: 0)
                if CpuTop.asciiLowercased(proc.exe) == "m6-run" || CpuTop.launcherOf(proc) != nil {
                    result = true
                    break
                }
                guard ppid > 1, visited.insert(ppid).inserted else { break }
                curPid = ppid
            }
            for p in chain { agentCache[p] = result }
            return result
        }

        var activeWorkerCount = 0
        var totalActiveCpuNs: UInt64 = 0
        var bgCpuNs: UInt64 = 0
        var utilityCpuNs: UInt64 = 0
        var maxWorkerBgShare = 0.0
        var maxWorkerUtilityShare = 0.0
        var ptimeNs: UInt64 = 0
        var runnableTimeNs: UInt64 = 0
        var pageWaitTimeNs: UInt64 = 0
        var agentLogicalWrites: UInt64 = 0

        for pid in tracked.keys {
            guard var t = tracked[pid], !t.skipped else { continue }
            pageWaitTimeNs &+= t.deltaPageWait

            let isActive = (windowNs > 0 && t.deltaCpu > minActiveCpuNs)
            let needSubtree = (t.deltaLogicalWrites > 0) || isActive
            guard needSubtree else { continue }

            let path: String
            if let cached = t.resolvedPath {
                path = cached
            } else {
                let resolved = CpuTopSampler.path(pid) ?? t.comm
                t.resolvedPath = resolved
                tracked[pid] = t
                path = resolved
            }

            let inAgent = inAgentSubtreeLazy(pid)
            if t.deltaLogicalWrites > 0 && inAgent {
                agentLogicalWrites &+= t.deltaLogicalWrites
            }

            guard isActive else { continue }
            guard !CpuTopSampler.isExcludedUIRenderer(path: path) else { continue }
            let exe = CpuTop.asciiLowercased(CpuTop.executableName(for: path))
            guard inAgent || CpuTopSampler.isComputeWorkerBinary(exe) else { continue }

            activeWorkerCount += 1
            totalActiveCpuNs &+= t.deltaCpu
            bgCpuNs &+= t.deltaBg
            utilityCpuNs &+= t.deltaUtil
            ptimeNs &+= t.deltaPtime
            runnableTimeNs &+= t.deltaRunnable
            let shareBg = min(1.0, Double(t.deltaBg) / Double(t.deltaCpu))
            let shareUtil = min(1.0, Double(t.deltaUtil) / Double(t.deltaCpu))
            if shareBg > maxWorkerBgShare { maxWorkerBgShare = shareBg }
            if shareUtil > maxWorkerUtilityShare { maxWorkerUtilityShare = shareUtil }
        }

        let aggBgShare = totalActiveCpuNs > 0 ? min(1.0, Double(bgCpuNs) / Double(totalActiveCpuNs)) : 0
        let aggUtilShare = totalActiveCpuNs > 0 ? min(1.0, Double(utilityCpuNs) / Double(totalActiveCpuNs)) : 0
        return M6ProcessQoSSnapshot(
            available: windowNs > 0,
            grade: windowNs > 0 ? .verifiedDerived : .unobservable,
            activeWorkerCount: activeWorkerCount,
            totalActiveCpuNs: totalActiveCpuNs,
            bgCpuNs: bgCpuNs,
            utilityCpuNs: utilityCpuNs,
            bgShare: aggBgShare,
            utilityShare: aggUtilShare,
            maxWorkerBgShare: maxWorkerBgShare,
            maxWorkerUtilityShare: maxWorkerUtilityShare,
            ptimeNs: ptimeNs,
            runnableTimeNs: runnableTimeNs,
            pageWaitTimeNs: pageWaitTimeNs,
            agentSubtreeLogicalWriteBytes: agentLogicalWrites,
            sccacheRunning: sccacheRunning,
            windowSeconds: Double(windowNs) / 1_000_000_000.0,
            timestamp: Date()
        )
    }
}
