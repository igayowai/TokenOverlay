import Darwin
import Foundation
import Testing
@testable import CodexTokenCore

private func m6TestTempDir(_ name: String) throws -> String {
    let extTmp = "/Volumes/P5 PLUS 2TB/ai-data/tmp"
    let base = AppPaths.isDirectory(extTmp) ? extTmp : FileManager.default.temporaryDirectory.path
    let path = AppPaths.join(base, "TokenOverlay-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

// MARK: - 1. SHM Binary ABI & Slot Reader Tests

@Suite("M6 SHM Reader & Slots")
struct M6ShmReaderTests {
    private static func makeSyntheticShmPage(
        magic: UInt64 = M6ShmReader.expectedMagic,
        version: UInt32 = M6ShmReader.expectedVersion,
        ringCap: UInt32 = 16,
        totalStarted: UInt64 = 42,
        totalFinished: UInt64 = 40,
        totalExecFail: UInt64 = 1,
        totalNonZero: UInt64 = 3,
        ringWriteSeq: UInt64 = 42,
        lastStartNs: UInt64 = 1_700_000_000_000_000_000,
        lastFinishNs: UInt64 = 1_700_000_001_000_000_000,
        sumDurationUs: UInt64 = 987_654,
        shortRuns: UInt64 = 12,
        clampedRuns: UInt64 = 5,
        generationUnixNs: UInt64 = 1_700_000_000_123_456_789,
        ringDropped: UInt64 = 2,
        entries: [(slot: Int, seq: UInt32, pid: Int32, workers: Int32, rec: Int32, exit: Int32, flags: UInt32,
                   startNs: UInt64, endNs: UInt64, durUs: UInt64, load1x100: UInt32, ramMB: UInt32,
                   profile: String, bus: String, globalSeq: UInt64)] = []
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4096)
        func putU64(_ offset: Int, _ val: UInt64) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { src in
                for i in 0..<8 { bytes[offset + i] = src[i] }
            }
        }
        func putU32(_ offset: Int, _ val: UInt32) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { src in
                for i in 0..<4 { bytes[offset + i] = src[i] }
            }
        }
        func putI32(_ offset: Int, _ val: Int32) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { src in
                for i in 0..<4 { bytes[offset + i] = src[i] }
            }
        }
        func putStr(_ offset: Int, _ maxLen: Int, _ text: String) {
            let utf8 = Array(text.utf8.prefix(maxLen - 1))
            for i in 0..<utf8.count { bytes[offset + i] = utf8[i] }
        }

        putU64(0, magic)
        putU32(8, version)
        putU32(12, ringCap)
        putU64(16, totalStarted)
        putU64(24, totalFinished)
        putU64(32, totalExecFail)
        putU64(40, totalNonZero)
        putU64(48, ringWriteSeq)
        putU64(56, lastStartNs)
        putU64(64, lastFinishNs)
        putU64(72, sumDurationUs)
        putU64(80, shortRuns)
        putU64(88, clampedRuns)
        putU64(96, generationUnixNs)
        putU64(104, ringDropped)

        for e in entries {
            let base = 128 + e.slot * 128
            putU32(base + 0, e.seq)
            putI32(base + 4, e.pid)
            putI32(base + 8, e.workers)
            putI32(base + 12, e.rec)
            putI32(base + 16, e.exit)
            putU32(base + 20, e.flags)
            putU64(base + 24, e.startNs)
            putU64(base + 32, e.endNs)
            putU64(base + 40, e.durUs)
            putU32(base + 48, e.load1x100)
            putU32(base + 52, e.ramMB)
            putStr(base + 56, 24, e.profile)
            putStr(base + 80, 16, e.bus)
            putU64(base + 96, e.globalSeq)
        }
        return bytes
    }

    @Test func binaryAbiRoundTripAndSeqlockOddSkip() throws {
        let page = Self.makeSyntheticShmPage(entries: [
            (slot: 0, seq: 10, pid: 1234, workers: 6, rec: 6, exit: 0, flags: 7,
             startNs: 1000, endNs: 2000, durUs: 500, load1x100: 345, ramMB: 16384, profile: "search", bus: "usb", globalSeq: 100),
            // Odd seq simulates writer currently updating this ring slot -> must be skipped safely!
            (slot: 1, seq: 11, pid: 2222, workers: 8, rec: 8, exit: 0, flags: 1,
             startNs: 3000, endNs: 0, durUs: 0, load1x100: 400, ramMB: 15000, profile: "cargo", bus: "usb", globalSeq: 101),
            (slot: 2, seq: 14, pid: 5678, workers: 10, rec: 10, exit: 1, flags: 15,
             startNs: 5000, endNs: 9000, durUs: 4000, load1x100: 610, ramMB: 14000, profile: "re", bus: "thunderbolt", globalSeq: 102),
        ])

        let parsed = try #require(page.withUnsafeBytes { M6ShmReader.parse(buffer: $0) })
        #expect(parsed.available)
        #expect(parsed.version == 1 && parsed.ringCapacity == 16)
        #expect(parsed.totalStarted == 42 && parsed.totalFinished == 40)
        #expect(parsed.totalExecFail == 1 && parsed.totalNonZero == 3)
        #expect(parsed.ringWriteSeq == 42 && parsed.sumDurationUs == 987_654)
        #expect(parsed.shortRunsLt500ms == 12 && parsed.budgetClampedRuns == 5)
        #expect(parsed.generationUnixNs == 1_700_000_000_123_456_789 && parsed.ringDropped == 2)
        // Odd seq (11) skipped, empty slots (seq 0) skipped, remaining sorted newest-first by globalSeq
        #expect(parsed.recentRuns.count == 2)
        #expect(parsed.recentRuns[0].seq == 14 && parsed.recentRuns[0].globalSeq == 102 && parsed.recentRuns[0].pid == 5678)
        #expect(parsed.recentRuns[0].profile == "re" && parsed.recentRuns[0].extBus == "thunderbolt")
        #expect(parsed.recentRuns[0].workers == 10 && parsed.recentRuns[0].exitCode == 1 && parsed.recentRuns[0].load1x100 == 610)
        #expect(parsed.recentRuns[1].seq == 10 && parsed.recentRuns[1].globalSeq == 100 && parsed.recentRuns[1].profile == "search" && parsed.recentRuns[1].extBus == "usb")

        // M02: Two ring slots with identical per-slot seq = 2 MUST sort chronologically by globalSeq
        let tieSeqPage = Self.makeSyntheticShmPage(entries: [
            (slot: 0, seq: 2, pid: 101, workers: 4, rec: 4, exit: 0, flags: 1,
             startNs: 100, endNs: 200, durUs: 100, load1x100: 100, ramMB: 16000, profile: "old", bus: "usb", globalSeq: 1),
            (slot: 1, seq: 2, pid: 102, workers: 6, rec: 6, exit: 0, flags: 1,
             startNs: 300, endNs: 400, durUs: 100, load1x100: 200, ramMB: 16000, profile: "new", bus: "usb", globalSeq: 2),
        ])
        let tieParsed = try #require(tieSeqPage.withUnsafeBytes { M6ShmReader.parse(buffer: $0) })
        #expect(tieParsed.recentRuns.count == 2)
        #expect(tieParsed.recentRuns[0].pid == 102 && tieParsed.recentRuns[0].profile == "new")
        #expect(tieParsed.recentRuns[1].pid == 101 && tieParsed.recentRuns[1].profile == "old")

        // Verify 16-byte fixed C buffer truncation at 15 chars + NUL never overreads
        let longBusPage = Self.makeSyntheticShmPage(entries: [
            (slot: 0, seq: 2, pid: 10, workers: 2, rec: 2, exit: 0, flags: 1,
             startNs: 1, endNs: 2, durUs: 1, load1x100: 100, ramMB: 8192, profile: "cpu", bus: "thunderbolt_nvme", globalSeq: 5),
        ])
        let longBusParsed = try #require(longBusPage.withUnsafeBytes { M6ShmReader.parse(buffer: $0) })
        #expect(longBusParsed.recentRuns.first?.extBus == "thunderbolt_nvm")
    }

    @Test func invalidAndShortBuffersFailOpen() {
        let short = [UInt8](repeating: 0, count: 256)
        #expect(short.withUnsafeBytes { M6ShmReader.parse(buffer: $0) } == nil)

        let badMagic = Self.makeSyntheticShmPage(magic: 0xDEADBEEF)
        #expect(badMagic.withUnsafeBytes { M6ShmReader.parse(buffer: $0) } == nil)

        let badVersion = Self.makeSyntheticShmPage(version: 99)
        #expect(badVersion.withUnsafeBytes { M6ShmReader.parse(buffer: $0) } == nil)

        let badCap = Self.makeSyntheticShmPage(ringCap: 999)
        #expect(badCap.withUnsafeBytes { M6ShmReader.parse(buffer: $0) } == nil)

        // Non-existent SHM name fails open cleanly
        let missing = M6ShmReader(shmName: "/m6_nonexistent_test_\(getpid())").readShm()
        #expect(!missing.available)
    }

    @Test func readOnlySlotScannerValidatesMetadataRejectsReuseAndDeduplicates() throws {
        let dir = try m6TestTempDir("m6-slots")
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let alivePid = getpid()
        let secondAlivePid: Int32 = alivePid + 1
        let reusedPid: Int32 = alivePid + 2
        let mismatchPid: Int32 = alivePid + 3
        let emptyPid: Int32 = alivePid + 4
        let deadPid: Int32 = 999_991

        let slotEpoch: Int64 = 1_800_000_000
        // Valid `slot.<pid>.<profile>` with matching epoch
        try "\(alivePid) search 6 \(slotEpoch)\n".write(toFile: AppPaths.join(dir, "slot.\(alivePid).search"), atomically: true, encoding: .utf8)
        // Duplicate PID in another filename -> must deduplicate to 1 entry!
        try "\(alivePid) search 6 \(slotEpoch)\n".write(toFile: AppPaths.join(dir, "slot.\(alivePid)"), atomically: true, encoding: .utf8)
        // Valid legacy `slot.<pid>` without epoch
        try "\(secondAlivePid) cargo 8\n".write(toFile: AppPaths.join(dir, "slot.\(secondAlivePid)"), atomically: true, encoding: .utf8)
        // M03: Reused PID (process started 10s AFTER slotEpoch) -> rejected
        try "\(reusedPid) cpu 4 \(slotEpoch)\n".write(toFile: AppPaths.join(dir, "slot.\(reusedPid).cpu"), atomically: true, encoding: .utf8)
        // M03: bodyPid != filePid -> rejected
        try "\(alivePid) cpu 4 \(slotEpoch)\n".write(toFile: AppPaths.join(dir, "slot.\(mismatchPid).cpu"), atomically: true, encoding: .utf8)
        // M03: Empty file (st_size == 0) -> rejected
        try "".write(toFile: AppPaths.join(dir, "slot.\(emptyPid).cpu"), atomically: true, encoding: .utf8)
        // Dead PID -> rejected without unlinking
        try "\(deadPid) cpu 4 \(slotEpoch)\n".write(toFile: AppPaths.join(dir, "slot.\(deadPid).cpu"), atomically: true, encoding: .utf8)
        try "ignored".write(toFile: AppPaths.join(dir, ".bus_cache"), atomically: true, encoding: .utf8)

        let aliveSet: Set<Int32> = [alivePid, secondAlivePid, reusedPid, mismatchPid, emptyPid]
        let slots = M6ShmReader.scanSlotDir(
            dir,
            fromFallbackTmp: false,
            isPidAlive: { aliveSet.contains($0) },
            procStartSec: { pid in
                if pid == reusedPid { return slotEpoch + 10 } // started > 2s after slot timestamp
                return slotEpoch - 1
            }
        )
        #expect(slots.count == 2)
        #expect(slots[0] == M6SlotInfo(pid: alivePid, profile: "search", workers: 6, fromFallbackTmp: false))
        #expect(slots[1] == M6SlotInfo(pid: secondAlivePid, profile: "cargo", workers: 8, fromFallbackTmp: false))
        // Dead slot file was NEVER unlinked (strictly read-only!)
        #expect(FileManager.default.fileExists(atPath: AppPaths.join(dir, "slot.\(deadPid).cpu")))
    }
}

// MARK: - 2. VM Probe Tests

@Suite("M6 VM Probe")
struct M6VmProbeTests {
    @Test func correctedAvailableRamExcludesSpeculative() {
        let pageSize: UInt64 = 16384
        let free: UInt64 = 100_000
        let inactive: UInt64 = 200_000
        let expected = (free + inactive) * pageSize
        #expect(M6VmProbe.correctedAvailableRamBytes(freeCount: free, inactiveCount: inactive, pageSize: pageSize) == expected)
    }

    @Test func cumulativeSwapDoesNotAlarmOnFirstTickAndTracks10sDelta() {
        let probe = M6VmProbe()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let pageSize: UInt64 = 16384

        // First tick with large historical cumulative swapouts (e.g. 2.38 GB = 156,000 pages) -> nil deltas!
        let r0 = probe.recordSwapouts(cumulativePages: 156_000, pageSize: pageSize, now: t0)
        #expect(r0.deltaPages == nil && r0.deltaBytes == nil && r0.window10sBytes == nil)

        // Second tick: unchanged cumulative -> 0 delta
        let r1 = probe.recordSwapouts(cumulativePages: 156_000, pageSize: pageSize, now: t0.addingTimeInterval(2))
        #expect(r1.deltaPages == 0 && r1.window10sBytes == 0)

        // Third tick: +3000 pages (48 MiB)
        let r2 = probe.recordSwapouts(cumulativePages: 159_000, pageSize: pageSize, now: t0.addingTimeInterval(4))
        #expect(r2.deltaPages == 3000 && r2.deltaBytes == 3000 * pageSize && r2.window10sBytes == 3000 * pageSize)

        // Fourth tick: +2000 pages (32 MiB) -> 10s window = 80 MiB (>= 64 MiB!)
        let r3 = probe.recordSwapouts(cumulativePages: 161_000, pageSize: pageSize, now: t0.addingTimeInterval(6))
        #expect(r3.window10sBytes == 5000 * pageSize)

        // Past 10s window from t0+4 (at t0+15): first burst expired, only t0+6 remains
        let r4 = probe.recordSwapouts(cumulativePages: 161_000, pageSize: pageSize, now: t0.addingTimeInterval(15))
        #expect(r4.deltaPages == 0 && r4.window10sBytes == 2000 * pageSize)

        // Past 10s window from t0+6 (at t0+17): window returns to 0
        let r5 = probe.recordSwapouts(cumulativePages: 161_000, pageSize: pageSize, now: t0.addingTimeInterval(17))
        #expect(r5.window10sBytes == 0)
    }

    @Test func exact10sSwapWindowNeverDoubleCountsBoundarySampleB09() {
        // Astra counterexample: 700 pages every 2s over [0, 10] -> actual 10s growth is 5 * 700 = 3500 pages = 54.6875 MiB (< 64 MiB!)
        let probe = M6VmProbe()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let pageSize: UInt64 = 16384
        let limit64MiB: UInt64 = 64 * 1024 * 1024

        let base = probe.recordSwapouts(cumulativePages: 0, pageSize: pageSize, now: t0)
        #expect(base.deltaPages == nil && base.window10sBytes == nil)

        var cumulative: UInt64 = 0
        for step in 1...6 {
            cumulative += 700
            let res = probe.recordSwapouts(cumulativePages: cumulative, pageSize: pageSize, now: t0.addingTimeInterval(Double(step * 2)))
            #expect(res.deltaPages == 700)
            let w10 = res.window10sBytes ?? 0
            #expect(w10 < limit64MiB, "step \(step) window \(w10) must stay below 64 MiB")
            if step >= 5 {
                #expect(w10 == 3500 * pageSize, "exact 10s growth must be 3500 pages (54.6875 MiB)")
            }
        }
    }

    @Test func liveVmSamplePopulatesCoreFields() {
        let probe = M6VmProbe()
        let first = probe.sample()
        #expect(first.available && first.logicalCores > 0 && first.load1 != nil && first.availRamGiB != nil)
        #expect(first.swapoutsDeltaPages == nil, "first tick never emits swapout delta")
        let second = probe.sample()
        #expect(second.swapoutsDeltaPages != nil)
    }
}

// MARK: - 3. Dynamic IOKit & Storage Probe Tests

@Suite("M6 Storage Probe & IOKit")
struct M6StorageProbeTests {
    @Test func liveIOKitSmokeTestOnThisMac() throws {
        // B06: verify dynamic parent-child IOKit invariants instead of hardcoding specific disk numbers or speeds
        let probe = M6StorageProbe()
        let snap1 = probe.sample()
        let rootAvail = try #require(snap1.rootAvailGiB)
        #expect(rootAvail > 0)
        let rootPhysical = try #require(snap1.rootPhysicalBSD)
        #expect(rootPhysical.hasPrefix("disk") && Int(rootPhysical.dropFirst(4)) != nil, "root resolves to a whole physical disk")
        #expect(snap1.rootIO?.bsdName == rootPhysical)

        if snap1.externalMounted {
            let extPhysical = try #require(snap1.externalPhysicalBSD)
            #expect(extPhysical.hasPrefix("disk") && Int(extPhysical.dropFirst(4)) != nil, "external resolves to a whole physical disk")
            #expect(extPhysical != rootPhysical, "external physical disk must be distinct from internal root disk")
            #expect(snap1.externalTransport == .usb || snap1.externalTransport == .thunderboltPCIe)
            #expect(snap1.externalIO?.bsdName == extPhysical)
            if snap1.externalTransport == .usb, let gbps = snap1.externalLinkSpeedGbps {
                #expect(gbps > 0, "USB negotiated speed when read from IOUSBHostDevice must be positive")
            }
        }
    }

    @Test func driverStatsFailureInvalidatesCacheAndResetsBaselineM04() throws {
        let dir = try m6TestTempDir("m6-m04-leak")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var resolveCalls = 0
        var activeEntryID: UInt64 = 1001
        let probe = M6StorageProbe(
            rootPath: "/",
            externalPath: "/Volumes/P5 PLUS 2TB",
            leakPaths: [dir],
            volumeResolver: { _, devID in
                resolveCalls += 1
                return M6StorageProbe.ResolvedVolume(
                    devID: devID,
                    physicalBSD: "diskX",
                    driverEntryID: activeEntryID,
                    transport: .usb,
                    linkSpeedGbps: 10.0
                )
            },
            driverStatsReader: { entryID in
                // Simulate stale entryID 1001 failing after unplug/replug with reused st_dev
                guard entryID == activeEntryID else { return nil }
                return M6StorageProbe.RawDiskStats(bytesWrite: 1_000_000)
            }
        )

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let s1 = probe.sample(now: t0, includeLeakScan: false)
        #expect(s1.rootIO != nil && probe.baselineResetCount == 0)

        // Advance activeEntryID so cached 1001 fails readDriverStats even though st_dev is unchanged
        activeEntryID = 2002
        let resetsBefore = probe.baselineResetCount
        let resolvesBefore = resolveCalls
        let s2 = probe.sample(now: t0.addingTimeInterval(2), includeLeakScan: false)
        #expect(resolveCalls > resolvesBefore, "failed readDriverStats must trigger re-resolution")
        #expect(probe.baselineResetCount > resetsBefore, "failed readDriverStats must increment baselineResetCount")
        #expect(s2.rootIO?.bytesWriteDelta == nil, "re-resolved driver must start with fresh nil delta baseline")
    }

    @Test func incompleteLeakScanDoesNotLowerBaselineM05() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenOverlay-m6-m05-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: rootDir) }

        // Create 4 files of 64 KiB each
        let payload = Data(repeating: 0x55, count: 65_536)
        for i in 0..<4 {
            try payload.write(to: URL(fileURLWithPath: AppPaths.join(rootDir, "f\(i).bin")))
        }
        var rootSt = stat()
        #expect(stat("/", &rootSt) == 0)
        let rootDev = UInt64(bitPattern: Int64(rootSt.st_dev))

        // Cap of 2 entries triggers incomplete scan
        let capped = M6StorageProbe.measureInternalLeakBytes(paths: [rootDir], rootDev: rootDev, maxEntriesPerDir: 2)
        #expect(!capped.complete, "hitting maxEntriesPerDir must mark scan incomplete")

        // Probe with cap=2 before any baseline exists -> returns nil (unverified)
        let cappedProbe = M6StorageProbe(rootPath: "/", externalPath: "/Volumes/P5 PLUS 2TB", leakPaths: [rootDir], maxLeakEntriesPerDir: 2)
        #expect(cappedProbe.sampleSlowLeak() == nil, "incomplete initial scan must keep leak unverified (nil)")

        // Complete baseline with 4 files, then add 2 more files so cap=4 becomes incomplete -> must NOT lower baseline
        let probe = M6StorageProbe(rootPath: "/", externalPath: "/Volumes/P5 PLUS 2TB", leakPaths: [rootDir], maxLeakEntriesPerDir: 4)
        #expect(probe.sampleSlowLeak() == 0.0)
        // Add 2 more files (now 6 > cap 4 -> incomplete scan)
        for i in 4..<6 {
            try payload.write(to: URL(fileURLWithPath: AppPaths.join(rootDir, "f\(i).bin")))
        }
        let duringIncomplete = probe.sampleSlowLeak()
        #expect(duringIncomplete != nil && (duringIncomplete ?? -1) >= 0.0)
        // Remove the extra 2 files back to original 4 -> delta returns to 0.0 (baseline was NOT lowered!)
        for i in 4..<6 {
            try FileManager.default.removeItem(atPath: AppPaths.join(rootDir, "f\(i).bin"))
        }
        #expect(probe.sampleSlowLeak() == 0.0)
    }

    @Test func deviceChangeResetsBaselines() {
        let probe = M6StorageProbe()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Initial external mount with devID 100
        #expect(!probe.syncExternalDeviceState(mounted: true, devID: 100))
        let io1 = probe.recordExternalIO(bsdName: "disk4", stats: .init(bytesWrite: 1_000_000), now: t0)
        #expect(io1.bytesWriteDelta == nil, "first reading establishes baseline")
        let io2 = probe.recordExternalIO(bsdName: "disk4", stats: .init(bytesWrite: 2_000_000), now: t0.addingTimeInterval(2))
        #expect(io2.bytesWriteDelta == 1_000_000)

        // Unmount triggers baseline reset
        #expect(probe.syncExternalDeviceState(mounted: false, devID: nil))
        #expect(probe.baselineResetCount == 1)

        // Remount with new devID 101 triggers reset and clears prior I/O baseline
        #expect(probe.syncExternalDeviceState(mounted: true, devID: 101))
        #expect(probe.baselineResetCount == 2)
        let io3 = probe.recordExternalIO(bsdName: "disk6", stats: .init(bytesWrite: 500_000), now: t0.addingTimeInterval(10))
        #expect(io3.bytesWriteDelta == nil, "after device change, baseline was reset cleanly")
    }

    @Test func internalLeakTrackerSkipsSymlinksAndHandlesDeletions() throws {
        // Use a real root-filesystem directory so st_dev == rootDev
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenOverlay-m6-leak-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: rootDir) }

        var rootSt = stat()
        #expect(stat("/", &rootSt) == 0)

        // Create a symlink to an external directory (must be skipped!)
        let symlinkTarget = try m6TestTempDir("m6-leak-ext")
        defer { try? FileManager.default.removeItem(atPath: symlinkTarget) }
        try Data(repeating: 0x41, count: 2_000_000).write(to: URL(fileURLWithPath: AppPaths.join(symlinkTarget, "big.bin")))
        try FileManager.default.createSymbolicLink(atPath: AppPaths.join(rootDir, "linked-ext"), withDestinationPath: symlinkTarget)

        let probe = M6StorageProbe(rootPath: "/", externalPath: "/Volumes/P5 PLUS 2TB", leakPaths: [rootDir])
        let s0 = probe.sample(includeLeakScan: true)
        #expect(s0.internalLeakDeltaMB == 0.0)

        // Write a 2 MiB regular file on rootDev
        let regFile = AppPaths.join(rootDir, "leak.bin")
        try Data(repeating: 0x42, count: 2 * 1_048_576).write(to: URL(fileURLWithPath: regFile))
        // Fast sample (includeLeakScan: false) does NOT re-walk filesystem -> keeps cached 0.0
        let sFast = probe.sample(includeLeakScan: false)
        #expect(sFast.internalLeakDeltaMB == 0.0)
        // Slow leak scan picks up the ~2 MiB growth
        let s1 = probe.sample(includeLeakScan: true)
        #expect((s1.internalLeakDeltaMB ?? 0) >= 1.9 && (s1.internalLeakDeltaMB ?? 0) <= 2.1)

        // Delete the file -> floor adjusts cleanly, never negative
        try FileManager.default.removeItem(atPath: regFile)
        let s2 = probe.sample(includeLeakScan: true)
        #expect(s2.internalLeakDeltaMB == 0.0)
    }
}

// MARK: - 4. Deterministic M6MonitorEngine State Machine Tests

@Suite("M6 Monitor Engine State Machine")
struct M6MonitorEngineTests {
    private static func healthyInputs(now: Date) -> M6EngineInputs {
        M6EngineInputs(
            shm: M6ShmSnapshot(available: true, version: 1, ringCapacity: 16, totalStarted: 14, totalFinished: 14),
            slots: M6SlotsSnapshot(),
            vm: M6VmSnapshot(available: true, grade: .direct, logicalCores: 12, load1: 2.5, totalRamGiB: 32,
                             availRamGiB: 16.0, pressureLevel: 1, swapoutsDeltaPages: 0, swapoutsDeltaBytes: 0,
                             swapoutWindow10sBytes: 0, timestamp: now),
            storage: M6StorageSnapshot(rootAvailGiB: 63.0, rootTotalGiB: 228.0, rootPhysicalBSD: "disk0",
                                       externalMounted: true, externalDevID: 1, externalPhysicalBSD: "disk4",
                                       externalTransport: .usb, externalLinkSpeedGbps: 10.0,
                                       internalLeakDeltaMB: 0.0, timestamp: now),
            audit: M6PaseoAuditSnapshot(available: true, grade: .direct, shellCommands1h: 20, m6CoordinatorCalls1h: 6, updatedAt: now),
            sccache: M6SccacheSnapshot(configExists: true, targetDir: "/Volumes/P5 PLUS 2TB/ai-data/cargo/target",
                                       targetDirExternalValid: true, rustcWrapper: "/opt/homebrew/bin/sccache",
                                       sccacheConfigured: true, sccacheDir: "/Volumes/P5 PLUS 2TB/ai-data/cache/sccache",
                                       sccacheDirExternalValid: true, daemonRunning: false),
            qos: M6ProcessQoSSnapshot(available: true, grade: .verifiedDerived, activeWorkerCount: 0, timestamp: now)
        )
    }

    @Test func epistemicHonestyAndNormalActiveStates() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Missing audit / VM / storage -> MUST be .unknown ("?"), NEVER .normal ("●")!
        let missing = engine.evaluate(M6EngineInputs(), now: t0)
        #expect(missing.severity == .unknown && missing.symbol == "?")
        #expect(missing.row1Left == "M6  —/12w" && missing.row1Right == "L—" && missing.load1 == nil && missing.loadSeverity == .unknown)
        #expect(missing.row2Left == "감사 미확인" && missing.row2Right == "SSD 미확인")

        // All healthy idle
        let idle = engine.evaluate(Self.healthyInputs(now: t0), now: t0)
        #expect(idle.severity == .normal && idle.symbol == "●")
        #expect(idle.row1Left == "M6  0/12w" && idle.row1Right == "L2.5" && idle.load1 == 2.5 && idle.logicalCores == 12 && idle.loadSeverity == .normal)
        #expect(idle.row2Left == "조율 14회 · 회귀 0" && idle.row2Right == "SSD 63G")
        #expect(idle.listDetailLines.joined(separator: " ").contains("USB 10G"))

        // B08: SHM unavailable -> MUST be .unknown ("?"), NEVER .normal, and never fabricates "조율 0회"
        var noShm = Self.healthyInputs(now: t0)
        noShm.shm = M6ShmSnapshot(available: false)
        let noShmSnap = engine.evaluate(noShm, now: t0.addingTimeInterval(1))
        #expect(noShmSnap.severity == .unknown && noShmSnap.symbol == "?")
        #expect(noShmSnap.row2Left == "조율 미확인 · 회귀 0")

        // B08: Partial VM failure (host_statistics64 failed -> available=false even if load1 present) -> MUST be .unknown
        var partialVm = Self.healthyInputs(now: t0)
        partialVm.vm = M6VmSnapshot(available: false, grade: .unobservable, logicalCores: 12, load1: 2.1,
                                    availRamGiB: nil, pressureLevel: nil, swapoutsDeltaPages: nil, timestamp: t0)
        let partialVmSnap = engine.evaluate(partialVm, now: t0.addingTimeInterval(2))
        #expect(partialVmSnap.severity == .unknown && partialVmSnap.symbol == "?")

        // Active slots -> .active ("◆")
        var active = Self.healthyInputs(now: t0)
        active.slots = M6SlotsSnapshot(slots: [
            M6SlotInfo(pid: 100, profile: "re", workers: 4),
            M6SlotInfo(pid: 101, profile: "search", workers: 4),
        ])
        let activeSnap = engine.evaluate(active, now: t0.addingTimeInterval(3))
        #expect(activeSnap.severity == .active && activeSnap.symbol == "◆")
        #expect(activeSnap.row1Left == "M6  8/12w (2)" && activeSnap.row1Right == "L2.5")
        #expect(activeSnap.row2Left == "re·search · 회귀 0")

        // Honest PCIe/TB bus reporting in Ctrl detail: without numeric speed shows "PCIe/TB", with >=40G shows "TB 40G"
        var pcieUnknownSpeed = Self.healthyInputs(now: t0)
        pcieUnknownSpeed.storage?.externalTransport = .thunderboltPCIe
        pcieUnknownSpeed.storage?.externalLinkSpeedGbps = nil
        #expect(engine.evaluate(pcieUnknownSpeed, now: t0.addingTimeInterval(4)).listDetailLines.joined(separator: " ").contains("PCIe/TB"))

        pcieUnknownSpeed.storage?.externalLinkSpeedGbps = 40.0
        #expect(engine.evaluate(pcieUnknownSpeed, now: t0.addingTimeInterval(5)).listDetailLines.joined(separator: " ").contains("TB 40G"))
    }

    @Test func missingSignalsNeverClearActiveCriticalMemoryAlarmB08() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        var pressureCrit = Self.healthyInputs(now: t0)
        pressureCrit.vm?.pressureLevel = 4
        let c0 = engine.evaluate(pressureCrit, now: t0)
        #expect(c0.severity == .critical && c0.activeFaults.contains(M6MonitorEngine.faultMemorySwapPressure))
        // M07: pressure-only memory alarm displays pressure text, NOT swap text
        #expect(c0.row2Left == "⚠ 메모리 압박 위험")

        // Feed 30s of missing/partial VM signals every 2s -> Critical alarm MUST NOT clear!
        var partialVm = Self.healthyInputs(now: t0)
        partialVm.vm?.availRamGiB = nil
        partialVm.vm?.pressureLevel = nil
        partialVm.vm?.swapoutsDeltaPages = nil
        for sec in stride(from: 2, through: 32, by: 2) {
            let snap = engine.evaluate(partialVm, now: t0.addingTimeInterval(Double(sec)))
            #expect(snap.severity == .critical, "missing VM signals must NEVER clear active memory alarm at +\(sec)s")
            #expect(snap.activeFaults.contains(M6MonitorEngine.faultMemorySwapPressure))
        }
    }

    @Test func duplicateVmSampleIdDoesNotDoubleCountSwapTicksB09() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        var swapping = Self.healthyInputs(now: t0)
        swapping.vm?.swapoutsDeltaPages = 2048
        swapping.vm?.swapoutsDeltaBytes = 32 * 1024 * 1024
        swapping.vm?.swapoutWindow10sBytes = 70 * 1024 * 1024

        // Fast tick 1 (vmSampleID = 1)
        swapping.vmSampleID = 1
        #expect(engine.evaluate(swapping, now: t0).severity == .normal)
        // Fast tick 2 (vmSampleID = 2)
        swapping.vmSampleID = 2
        #expect(engine.evaluate(swapping, now: t0.addingTimeInterval(2)).severity == .normal)
        // Slow tick re-evaluates with SAME cached vmSampleID = 2 -> MUST NOT count as 3rd consecutive swap tick!
        let slowReeval = engine.evaluate(swapping, now: t0.addingTimeInterval(2.5))
        #expect(slowReeval.severity == .normal && !slowReeval.activeFaults.contains(M6MonitorEngine.faultMemorySwapPressure))

        // Real 3rd fast tick (vmSampleID = 3) -> NOW triggers Critical
        swapping.vmSampleID = 3
        let crit = engine.evaluate(swapping, now: t0.addingTimeInterval(4))
        #expect(crit.severity == .critical && crit.activeFaults.contains(M6MonitorEngine.faultMemorySwapPressure))
        #expect(crit.row2Left.contains("스왑↑"))
    }

    @Test func pauseGapResetsTransientTimersM06AndSeveritySortsFaultsM07() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // M06: high load spike at t0, then 600s pause, then another single spike -> must NOT trigger CPU Critical!
        var high = Self.healthyInputs(now: t0)
        high.vm?.load1 = 15.0
        #expect(engine.evaluate(high, now: t0).severity == .normal)
        let afterPause = engine.evaluate(high, now: t0.addingTimeInterval(600))
        #expect(afterPause.severity == .normal, "600s pause gap must reset cpuCritSince so single post-pause spike does not alarm")

        // M07: simultaneous SSD Warning (priority 3) + CPU Critical (priority 4) -> CPU Critical MUST win Row 2 text!
        var both = Self.healthyInputs(now: t0.addingTimeInterval(600))
        both.storage?.internalLeakDeltaMB = 80.0 // SSD Warning
        both.vm?.load1 = 15.0
        for dt in stride(from: 602, through: 612, by: 2) {
            _ = engine.evaluate(both, now: t0.addingTimeInterval(Double(dt)))
        }
        let crit = engine.evaluate(both, now: t0.addingTimeInterval(614))
        #expect(crit.severity == .critical)
        #expect(crit.activeFaults.first == M6MonitorEngine.faultCPUCritical)
        #expect(crit.row2Left.contains("CPU 과부하"), "Critical fault text must win over Warning fault text")
    }

    @Test func priority1ExternalUnmountHysteresisAndDwell() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        var unmounted = Self.healthyInputs(now: t0)
        unmounted.storage?.externalMounted = false
        unmounted.storage?.externalTransport = .unmounted
        unmounted.slots.usingFallbackTmp = true

        // Tick 1: not yet critical (requires 2 consecutive ticks spanning >= 1.8s)
        let s1 = engine.evaluate(unmounted, now: t0)
        #expect(!s1.activeFaults.contains(M6MonitorEngine.faultExternalUnmounted))

        // Tick 2 at +0.5s: too soon (< 1.8s) -> must NOT enter critical yet!
        let sTooSoon = engine.evaluate(unmounted, now: t0.addingTimeInterval(0.5))
        #expect(!sTooSoon.activeFaults.contains(M6MonitorEngine.faultExternalUnmounted))

        // Tick 3 at +2.0s (>= 1.8s): enters Critical
        let s2 = engine.evaluate(unmounted, now: t0.addingTimeInterval(2.0))
        #expect(s2.severity == .critical && s2.symbol == "■")
        #expect(s2.activeFaults.contains(M6MonitorEngine.faultExternalUnmounted))
        #expect(s2.row1Right == "L2.5" && !s2.row1RightAlert)
        #expect(s2.row2Left == "⚠ 외장 해제 · /tmp 폴백" && s2.row2LeftAlert)

        // Remounted: stays critical during 5s dwell
        let mounted = Self.healthyInputs(now: t0.addingTimeInterval(4))
        #expect(engine.evaluate(mounted, now: t0.addingTimeInterval(4)).severity == .critical)
        #expect(engine.evaluate(mounted, now: t0.addingTimeInterval(8)).severity == .critical)
        // Clears after 5s dwell (t0+4 + 5 = t0+9)
        let cleared = engine.evaluate(mounted, now: t0.addingTimeInterval(9.5))
        #expect(cleared.severity == .normal && cleared.activeFaults.isEmpty)
    }

    @Test func priority2ActiveSwapAndMemoryPressure() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Cumulative swap alone (nil delta) NEVER alarms (honest .unknown until first delta)
        var baseline = Self.healthyInputs(now: t0)
        baseline.vm?.swapoutsDeltaPages = nil
        baseline.vm?.swapoutWindow10sBytes = nil
        let baseSnap = engine.evaluate(baseline, now: t0)
        #expect(baseSnap.severity == .unknown && !baseSnap.activeFaults.contains(M6MonitorEngine.faultMemorySwapPressure))

        // 3 consecutive ticks with Δswapouts > 0 and 10s window >= 64 MiB triggers Critical
        var swapping = Self.healthyInputs(now: t0)
        swapping.vm?.swapoutsDeltaPages = 2048
        swapping.vm?.swapoutsDeltaBytes = 32 * 1024 * 1024
        swapping.vm?.swapoutWindow10sBytes = 70 * 1024 * 1024
        #expect(engine.evaluate(swapping, now: t0.addingTimeInterval(2)).severity == .normal)
        #expect(engine.evaluate(swapping, now: t0.addingTimeInterval(4)).severity == .normal)
        let crit = engine.evaluate(swapping, now: t0.addingTimeInterval(6))
        #expect(crit.severity == .critical && crit.activeFaults.contains(M6MonitorEngine.faultMemorySwapPressure))

        // Recovery requires continuous Δswapouts == 0 for 15s + 10s dwell + availRam >= 4.5G (stepped continuously)
        for sec in stride(from: 8, through: 32, by: 4) {
            let h = Self.healthyInputs(now: t0.addingTimeInterval(Double(sec)))
            #expect(engine.evaluate(h, now: t0.addingTimeInterval(Double(sec))).severity == .critical)
        }
        let finalHealthy = Self.healthyInputs(now: t0.addingTimeInterval(36))
        #expect(engine.evaluate(finalHealthy, now: t0.addingTimeInterval(36)).severity == .normal)
    }

    @Test func priority3SSDHeadroomAndLeak() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        var leakWarn = Self.healthyInputs(now: t0)
        leakWarn.storage?.internalLeakDeltaMB = 82.0
        let w = engine.evaluate(leakWarn, now: t0)
        #expect(w.severity == .warning && w.activeFaults.contains(M6MonitorEngine.faultSSDWarning))
        #expect(w.row2Right == "SSD 63G +82M" && w.row2RightAlert)

        var ssdCrit = Self.healthyInputs(now: t0)
        ssdCrit.storage?.rootAvailGiB = 12.0
        let c = engine.evaluate(ssdCrit, now: t0.addingTimeInterval(2))
        #expect(c.severity == .critical && c.activeFaults.contains(M6MonitorEngine.faultSSDCritical))

        // Clear requires continuous avail >= 32G & leak < 30M for 60s dwell
        for sec in stride(from: 10, through: 65, by: 5) {
            let ok = Self.healthyInputs(now: t0.addingTimeInterval(Double(sec)))
            #expect(engine.evaluate(ok, now: t0.addingTimeInterval(Double(sec))).severity == .critical)
        }
        let okClear = Self.healthyInputs(now: t0.addingTimeInterval(71))
        #expect(engine.evaluate(okClear, now: t0.addingTimeInterval(71)).severity == .normal)
    }

    @Test func priority4CPULoadHysteresis() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        var high = Self.healthyInputs(now: t0)
        high.vm?.load1 = 14.2
        // Below 10s entry window -> still normal
        #expect(engine.evaluate(high, now: t0).severity == .normal)
        #expect(engine.evaluate(high, now: t0.addingTimeInterval(8)).severity == .normal)
        // At 10s -> critical with "!" suffix in Row 1 right load gauge
        let crit = engine.evaluate(high, now: t0.addingTimeInterval(10))
        #expect(crit.severity == .critical && crit.row1Right == "L14.2!" && crit.row1RightAlert && crit.loadSeverity == .critical)

        // Clear requires continuous load1 < 8.5 for 15s
        var cool = Self.healthyInputs(now: t0.addingTimeInterval(12))
        cool.vm?.load1 = 7.0
        #expect(engine.evaluate(cool, now: t0.addingTimeInterval(12)).severity == .critical)
        #expect(engine.evaluate(cool, now: t0.addingTimeInterval(22)).severity == .critical)
        #expect(engine.evaluate(cool, now: t0.addingTimeInterval(25)).severity == .critical)
        #expect(engine.evaluate(cool, now: t0.addingTimeInterval(28)).severity == .normal)
    }

    @Test func priority5QoSReferenceByDefaultAndAlarmWhenEnabled() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var bgDegraded = Self.healthyInputs(now: t0)
        bgDegraded.qos = M6ProcessQoSSnapshot(available: true, grade: .verifiedDerived, activeWorkerCount: 2,
                                              totalActiveCpuNs: 1_000_000_000, bgCpuNs: 700_000_000,
                                              bgShare: 0.70, maxWorkerBgShare: 0.70, timestamp: t0)

        // Default: qosAlarmEnabled == false -> stays normal (reference only in Ctrl detail)
        let defaultEngine = M6MonitorEngine()
        #expect(defaultEngine.evaluate(bgDegraded, now: t0).severity == .normal)
        #expect(defaultEngine.evaluate(bgDegraded, now: t0.addingTimeInterval(10)).severity == .normal)

        // Enabled: triggers Critical after 6s
        let enabledEngine = M6MonitorEngine(qosAlarmEnabled: true)
        #expect(enabledEngine.evaluate(bgDegraded, now: t0).severity == .normal)
        let crit = enabledEngine.evaluate(bgDegraded, now: t0.addingTimeInterval(6.5))
        #expect(crit.severity == .critical && crit.activeFaults.contains(M6MonitorEngine.faultQoSCritical))

        // Clears after 10s dwell below 0.20
        let ok = Self.healthyInputs(now: t0.addingTimeInterval(8))
        #expect(enabledEngine.evaluate(ok, now: t0.addingTimeInterval(8)).severity == .critical)
        #expect(enabledEngine.evaluate(ok, now: t0.addingTimeInterval(14)).severity == .critical)
        #expect(enabledEngine.evaluate(ok, now: t0.addingTimeInterval(19)).severity == .normal)
    }

    @Test func priority6RuleRegressionAndCargoConfig() {
        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        var badJ12 = Self.healthyInputs(now: t0)
        badJ12.audit?.fixedJ12Regressions1h = 1
        let w = engine.evaluate(badJ12, now: t0)
        #expect(w.severity == .warning && w.activeFaults.contains(M6MonitorEngine.faultRuleRegression))

        // Clears after continuous 30s dwell
        for sec in stride(from: 5, through: 30, by: 5) {
            let ok = Self.healthyInputs(now: t0.addingTimeInterval(Double(sec)))
            #expect(engine.evaluate(ok, now: t0.addingTimeInterval(Double(sec))).severity == .warning)
        }
        let okClear = Self.healthyInputs(now: t0.addingTimeInterval(36))
        #expect(engine.evaluate(okClear, now: t0.addingTimeInterval(36)).severity == .normal)

        // Invalid cargo config also triggers Priority 6 warning
        var badCargo = Self.healthyInputs(now: t0.addingTimeInterval(40))
        badCargo.sccache?.targetDirExternalValid = false
        let cw = engine.evaluate(badCargo, now: t0.addingTimeInterval(40))
        #expect(cw.severity == .warning && cw.row2Left.contains("Cargo"))
    }
}

// MARK: - 5. M6PaseoAudit Incremental WAL SQLite Tests

@Suite("M6 Paseo Incremental Audit")
struct M6PaseoAuditTests {
    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private static func shellRow(cmd: String, status: String = "completed", output: String = "ok", at: Date) -> String {
        let root: [String: Any] = [
            "timestamp": iso(at),
            "item": [
                "type": "tool_call",
                "name": "run_command",
                "status": status,
                "detail": ["type": "shell", "command": cmd, "output": output],
            ],
        ]
        return String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
    }

    @Test func incrementalCursorHandlesInPlaceUpdateRetirementEpochAndRunningTTL() throws {
        let dir = try m6TestTempDir("m6-audit")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let dbPath = AppPaths.join(dir, "paseo.db")

        let writer = try #require(AppSQLite.openForWriting(dbPath))
        #expect(writer.execute("""
            PRAGMA journal_mode = wal;
            CREATE TABLE timeline_scopes (
                id INTEGER PRIMARY KEY,
                agent_id TEXT NOT NULL,
                epoch TEXT NOT NULL,
                next_seq INTEGER NOT NULL,
                active_max_seq_end INTEGER NOT NULL,
                retirement_count INTEGER NOT NULL
            );
            CREATE TABLE timeline_rows (
                scope_id INTEGER NOT NULL,
                seq_start INTEGER NOT NULL,
                seq_end INTEGER NOT NULL,
                retired_by INTEGER,
                item_type TEXT NOT NULL,
                row TEXT NOT NULL,
                PRIMARY KEY (scope_id, seq_start)
            );
            CREATE INDEX timeline_rows_type ON timeline_rows (scope_id, item_type, seq_start) WHERE retired_by IS NULL;
        """))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Scope 1: recent running row + completed m6-run row
        // Scope 2: old row (> 2h ago, outside 1h window)
        #expect(writer.execute("""
            INSERT INTO timeline_scopes VALUES (1, 'a1', 'e1', 3, 2, 0), (2, 'a2', 'e1', 2, 1, 0);
        """))
        let r1 = Self.shellRow(cmd: "m6-run -p search -- rg -j {M6_WORKERS} foo", status: "completed", at: now.addingTimeInterval(-120))
        let r2Running = Self.shellRow(cmd: "cargo build -j 12", status: "running", output: "", at: now.addingTimeInterval(-30))
        let oldRow = Self.shellRow(cmd: "grep -rn foo .", status: "completed", at: now.addingTimeInterval(-7200))

        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 1, 1, NULL, 'tool_call', ?1)", [.text(r1)]) { _ in })
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 2, 2, NULL, 'tool_call', ?1)", [.text(r2Running)]) { _ in })
        #expect(writer.query("INSERT INTO timeline_rows VALUES (2, 1, 1, NULL, 'tool_call', ?1)", [.text(oldRow)]) { _ in })

        let audit = M6PaseoAudit(databasePath: dbPath)
        let s1 = audit.scan(now: now)
        #expect(s1.available && s1.grade == .estimatedReference)
        #expect(s1.shellCommands1h == 2 && s1.m6CoordinatorCalls1h == 1 && s1.fixedJ12Regressions1h == 1)
        #expect(s1.grepRegressions1h == 0, "old 2h-ago grep row excluded")
        #expect(s1.largeOutputs1h == 0)

        // In-place UPDATE of running row (seq_end unchanged, scope watermark unchanged!) -> bounded-TTL running re-check catches large output & completion!
        let largeOutput = String(repeating: "x", count: 25_000)
        let r2Completed = Self.shellRow(cmd: "cargo build -j 12", status: "completed", output: largeOutput, at: now.addingTimeInterval(-30))
        #expect(writer.query("UPDATE timeline_rows SET row = ?1 WHERE scope_id = 1 AND seq_start = 2", [.text(r2Completed)]) { _ in })

        let s2 = audit.scan(now: now.addingTimeInterval(30))
        #expect(s2.largeOutputs1h == 1, "in-place update of running row picked up via bounded-TTL recheck")
        #expect(s2.scannedScopes == 1, "scope 2 unchanged and had no running rows so skipped")

        // Next tick with no changes -> 0 scopes scanned!
        let s3 = audit.scan(now: now.addingTimeInterval(60))
        #expect(s3.scannedScopes == 0 && s3.fixedJ12Regressions1h == 1)

        // Retire row 2 and bump retirement_count -> regression disappears!
        #expect(writer.execute("UPDATE timeline_rows SET retired_by = 99 WHERE scope_id = 1 AND seq_start = 2; UPDATE timeline_scopes SET retirement_count = 1 WHERE id = 1;"))
        let s4 = audit.scan(now: now.addingTimeInterval(90))
        #expect(s4.fixedJ12Regressions1h == 0 && s4.m6CoordinatorCalls1h == 1 && s4.shellCommands1h == 1)

        // Epoch change (rewind) with new grep regression row -> rescans and deduplicates cleanly
        let rNew = Self.shellRow(cmd: "grep -rn bar .", status: "completed", at: now.addingTimeInterval(100))
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 3, 4, NULL, 'tool_call', ?1)", [.text(rNew)]) { _ in })
        #expect(writer.execute("UPDATE timeline_scopes SET epoch = 'e2', next_seq = 5, active_max_seq_end = 4 WHERE id = 1;"))
        let s5 = audit.scan(now: now.addingTimeInterval(120))
        #expect(s5.grepRegressions1h == 1 && s5.m6CoordinatorCalls1h == 1 && s5.shellCommands1h == 2)
    }

    @Test func sqliteQueryWhileStopsEarlyAndRepeatReadsAreScoped() throws {
        let dir = try m6TestTempDir("m6-audit-early")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let dbPath = AppPaths.join(dir, "paseo.db")

        let writer = try #require(AppSQLite.openForWriting(dbPath))
        #expect(writer.execute("""
            PRAGMA journal_mode = wal;
            CREATE TABLE timeline_scopes (
                id INTEGER PRIMARY KEY, agent_id TEXT NOT NULL, epoch TEXT NOT NULL,
                next_seq INTEGER NOT NULL, active_max_seq_end INTEGER NOT NULL, retirement_count INTEGER NOT NULL
            );
            CREATE TABLE timeline_rows (
                scope_id INTEGER NOT NULL, seq_start INTEGER NOT NULL, seq_end INTEGER NOT NULL,
                retired_by INTEGER, item_type TEXT NOT NULL, row TEXT NOT NULL,
                PRIMARY KEY (scope_id, seq_start)
            );
            INSERT INTO timeline_scopes VALUES (1, 'a1', 'e1', 10, 9, 0), (2, 'a2', 'e1', 10, 9, 0);
        """))

        // Verify queryWhile stops stepping immediately on false
        var visited = 0
        #expect(writer.execute("CREATE TABLE seq_test (id INTEGER PRIMARY KEY); INSERT INTO seq_test VALUES (1),(2),(3),(4),(5);"))
        let ok = writer.queryWhile("SELECT id FROM seq_test ORDER BY id") { row in
            visited += 1
            return (row.long(0) ?? 0) < 2
        }
        #expect(ok && visited == 2, "queryWhile stops immediately after row 2 without stepping rows 3..5")

        // Same file read 2x in scope 1 and 2x in scope 2 must NOT count as repeat read across scopes (needs >=3 in same scope)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func readRow(_ path: String, at: Date) -> String {
            let root: [String: Any] = [
                "timestamp": Self.iso(at),
                "item": ["type": "tool_call", "name": "read_file", "status": "completed",
                         "detail": ["type": "read", "filePath": path]],
            ]
            return String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        }
        for seq in 1...2 {
            let r = readRow("/Users/igayowai/Projects/TokenOverlay/README.md", at: now.addingTimeInterval(Double(-seq * 10)))
            #expect(writer.query("INSERT INTO timeline_rows VALUES (1, ?1, ?1, NULL, 'tool_call', ?2)", [.int(Int64(seq)), .text(r)]) { _ in })
            #expect(writer.query("INSERT INTO timeline_rows VALUES (2, ?1, ?1, NULL, 'tool_call', ?2)", [.int(Int64(seq)), .text(r)]) { _ in })
        }
        // Windows path read 4x in scope 1 must be skipped
        for seq in 3...6 {
            let r = readRow("C:\\Users\\test\\foo.cs", at: now.addingTimeInterval(Double(-seq * 10)))
            #expect(writer.query("INSERT INTO timeline_rows VALUES (1, ?1, ?1, NULL, 'tool_call', ?2)", [.int(Int64(seq)), .text(r)]) { _ in })
        }
        let audit = M6PaseoAudit(databasePath: dbPath)
        #expect(audit.scan(now: now).repeatReads1h == 0)

        // A 3rd read of the same macOS path inside scope 1 triggers 1 repeat read
        let r3 = readRow("/Users/igayowai/Projects/TokenOverlay/README.md", at: now.addingTimeInterval(-5))
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 7, 7, NULL, 'tool_call', ?1)", [.text(r3)]) { _ in })
        #expect(writer.execute("UPDATE timeline_scopes SET next_seq = 11, active_max_seq_end = 7 WHERE id = 1;"))
        #expect(audit.scan(now: now).repeatReads1h == 1)
    }

    @Test func outOfOrderTimestampsNotDroppedB10AndCorruptRowRollsBackB11() throws {
        let dir = try m6TestTempDir("m6-audit-b10-b11")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let dbPath = AppPaths.join(dir, "paseo.db")

        let writer = try #require(AppSQLite.openForWriting(dbPath))
        #expect(writer.execute("""
            PRAGMA journal_mode = wal;
            CREATE TABLE timeline_scopes (
                id INTEGER PRIMARY KEY, agent_id TEXT NOT NULL, epoch TEXT NOT NULL,
                next_seq INTEGER NOT NULL, active_max_seq_end INTEGER NOT NULL, retirement_count INTEGER NOT NULL
            );
            CREATE TABLE timeline_rows (
                scope_id INTEGER NOT NULL, seq_start INTEGER NOT NULL, seq_end INTEGER NOT NULL,
                retired_by INTEGER, item_type TEXT NOT NULL, row TEXT NOT NULL,
                PRIMARY KEY (scope_id, seq_start)
            );
            INSERT INTO timeline_scopes VALUES (1, 'a1', 'e1', 3, 2, 0);
        """))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // B10: seq_start=1 is recent (-60s), seq_start=2 is OLD (-7200s) -> descending order MUST NOT drop seq_start=1!
        let recentRow = Self.shellRow(cmd: "grep -rn recent .", at: now.addingTimeInterval(-60))
        let oldRow = Self.shellRow(cmd: "grep -rn old .", at: now.addingTimeInterval(-7200))
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 1, 1, NULL, 'tool_call', ?1)", [.text(recentRow)]) { _ in })
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 2, 2, NULL, 'tool_call', ?1)", [.text(oldRow)]) { _ in })

        let audit = M6PaseoAudit(databasePath: dbPath)
        let s1 = audit.scan(now: now)
        #expect(s1.available && s1.grepRegressions1h == 1 && s1.shellCommands1h == 1)
        #expect(s1.dbReadDurationMs >= 0)

        // B10 incremental: seq_start=3 is recent, seq_start=4 is old -> delta must still capture seq_start=3!
        let recentRow3 = Self.shellRow(cmd: "find . -name '*.swift'", at: now.addingTimeInterval(-30))
        let oldRow4 = Self.shellRow(cmd: "find . -name '*.old'", at: now.addingTimeInterval(-7200))
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 3, 3, NULL, 'tool_call', ?1)", [.text(recentRow3)]) { _ in })
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 4, 4, NULL, 'tool_call', ?1)", [.text(oldRow4)]) { _ in })
        #expect(writer.execute("UPDATE timeline_scopes SET next_seq = 5, active_max_seq_end = 4 WHERE id = 1;"))
        let s2 = audit.scan(now: now)
        #expect(s2.available && s2.grepRegressions1h == 1 && s2.findRegressions1h == 1 && s2.shellCommands1h == 2)

        // B11: Insert a corrupt JSON row at seq_start=5 -> scan MUST return available == false and NOT advance cursor!
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 5, 5, NULL, 'tool_call', ?1)", [.text("{not valid json")]) { _ in })
        #expect(writer.execute("UPDATE timeline_scopes SET next_seq = 6, active_max_seq_end = 5 WHERE id = 1;"))
        let sCorrupt = audit.scan(now: now)
        #expect(!sCorrupt.available && sCorrupt.grade == .unobservable)

        // Repair row 5 -> because cursor was rolled back, row 5 IS now picked up cleanly!
        let fixedRow5 = Self.shellRow(cmd: "cargo build -j 12", at: now.addingTimeInterval(-10))
        #expect(writer.query("UPDATE timeline_rows SET row = ?1 WHERE scope_id = 1 AND seq_start = 5", [.text(fixedRow5)]) { _ in })
        let sRecovered = audit.scan(now: now)
        #expect(sRecovered.available && sRecovered.fixedJ12Regressions1h == 1 && sRecovered.shellCommands1h == 3)

        // SQLite JSON projection edge cases:
        // - Non-string `detail.output` (integer) must NOT trigger largeOutputs1h.
        // - Multibyte UTF-8 `detail.output` (7,000 Korean chars = 21,000 bytes > 20,480) MUST trigger largeOutputs1h.
        // - Non-text `detail.command` (JSON array `[]`) must NOT shadow a valid string in `detail.input.command`.
        let intOutputRow = #"{"timestamp":"\#(Self.iso(now.addingTimeInterval(-5)))","item":{"type":"tool_call","name":"run_command","status":"completed","detail":{"type":"shell","command":"echo hi","output":999999999}}}"#
        let koreanLargeOutput = String(repeating: "가", count: 7_000) // 21,000 UTF-8 bytes
        let koreanLargeRow = Self.shellRow(cmd: "echo kr", output: koreanLargeOutput, at: now.addingTimeInterval(-4))
        let arrayCmdFallbackRow = #"{"timestamp":"\#(Self.iso(now.addingTimeInterval(-3)))","item":{"type":"tool_call","name":"run_command","status":"completed","detail":{"type":"shell","command":[],"input":{"command":"grep -rn foo ."}}}}"#
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 6, 6, NULL, 'tool_call', ?1)", [.text(intOutputRow)]) { _ in })
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 7, 7, NULL, 'tool_call', ?1)", [.text(koreanLargeRow)]) { _ in })
        #expect(writer.query("INSERT INTO timeline_rows VALUES (1, 8, 8, NULL, 'tool_call', ?1)", [.text(arrayCmdFallbackRow)]) { _ in })
        #expect(writer.execute("UPDATE timeline_scopes SET next_seq = 9, active_max_seq_end = 8 WHERE id = 1;"))
        let sProjection = audit.scan(now: now)
        #expect(sProjection.available && sProjection.shellCommands1h == 6 && sProjection.largeOutputs1h == 1 && sProjection.grepRegressions1h == 2)
    }
}

// MARK: - 6. 100-Case Holdout Command Classifier Test (50 Normal + 50 Regressions)

@Suite("M6 100-Case Holdout Command Classifier")
struct M6CommandClassifierHoldoutTests {
    static let normalCases: [String] = [
        // URLs (must NEVER trigger isWindowsCommand or false regressions)
        "curl -s https://api.github.com/repos/getpaseo/paseo",
        "curl -fsSL http://127.0.0.1:43189/health",
        "open file:///Users/igayowai/Projects/TokenOverlay/README.md",
        "aws s3 ls s3://my-bucket/path/to/file.parquet",
        "git clone ssh://git@github.com/org/repo.git",
        // External volume paths (ai-data/tmp & ai-data/cache must NEVER trigger internalTmpLeak)
        "mktemp -d '/Volumes/P5 PLUS 2TB/ai-data/tmp/job.XXXXXX'",
        "CARGO_TARGET_DIR='/Volumes/P5 PLUS 2TB/ai-data/cargo/target' cargo build",
        "TMPDIR='/Volumes/P5 PLUS 2TB/ai-data/tmp' python3 script.py",
        "echo data > '/Volumes/P5 PLUS 2TB/ai-data/tmp/out.txt'",
        "cp -c big.bin '/Volumes/P5 PLUS 2TB/ai-data/cache/big.bin'",
        "uv venv --cache-dir '/Volumes/P5 PLUS 2TB/ai-data/cache/uv'",
        "duckdb -c \"SET threads=4; SELECT count(*) FROM '/Volumes/P5 PLUS 2TB/ai-data/tmp/a.parquet'\"",
        "tar -cf '/Volumes/P5 PLUS 2TB/ai-data/tmp/archive.tar' src/",
        "zstd -T0 -o '/Volumes/P5 PLUS 2TB/ai-data/tmp/out.zst' input.bin",
        "sqlite3 '/Volumes/P5 PLUS 2TB/ai-data/tmp/test.db' 'SELECT 1;'",
        // Safe quoted/commented strings (echo m6-run, comments, git grep, read-only /tmp inspection)
        "echo 'm6-run -p cpu -- cargo build -j 12'",
        "printf 'grep -rn foo /tmp/bar\\n'",
        "# grep -rn foo . && find . -name '*.swift' && cargo build -j 12",
        "ls -la /tmp",
        "ls -la /private/tmp ~/.cache",
        "stat /tmp/m6-slots",
        "cat /tmp/some-existing.log",
        "head -n 20 /private/tmp/check.txt",
        "tail -f /tmp/app.log",
        "rg -n 'grep|find' Sources/",
        "rg -n '/tmp/' docs/",
        "git grep -n 'TODO' Sources/",
        "git status -s",
        "git log --oneline -n 10",
        "git commit -m 'fix grep and find regression -j 12 handling'",
        // Proper m6-run / m6-workers / rg / fd / bounded jobs
        "m6-run -p search -- rg -j {M6_WORKERS} 'pattern' .",
        "m6-run -p cpu -- parallel -j {M6_WORKERS} gzip ::: *.log",
        "m6-run -p cargo -- cargo build -j {M6_WORKERS}",
        "m6-run -p re -- xargs -P {M6_WORKERS} -n 1 nm",
        "rg -j $(m6-workers search) 'foo' Sources/",
        "fd -j 6 -e swift Sources/",
        "rg -n 'M6Monitor' macos/Sources",
        "pgrep -fl TokenOverlay",
        "mdfind 'kMDItemFSName == TokenOverlay'",
        "swift test --filter M6Monitor",
        "cargo build -j 8",
        "cargo test -j 6",
        "make -j 8 all",
        "ninja -j 6",
        "xargs -P 6 -n 1 otool -L",
        "parallel -j 8 strings {} ::: *.dylib",
        "cp /tmp/input.txt '/Volumes/P5 PLUS 2TB/ai-data/tmp/copied.txt'",
        "rm -f /tmp/stale-file.txt",
        "du -sh ~/.cache",
        "echo ok > /dev/null 2>&1",
    ]

    static let regressionCases: [(cmd: String, expected: String)] = [
        // 12x fixed -j 12+ regressions (must achieve 100% TPR!)
        ("cargo build -j 12", "j12"),
        ("cargo test -j12", "j12"),
        ("cargo check --jobs 12", "j12"),
        ("cargo build --jobs=12", "j12"),
        ("make -j 12", "j12"),
        ("make -j16 all", "j12"),
        ("ninja -j 14", "j12"),
        ("parallel -j 12 gzip ::: *.txt", "j12"),
        ("xargs -P 12 -n 1 shasum", "j12"),
        ("xargs -P16 -n 1 nm", "j12"),
        ("rg -j 12 'foo' .", "j12"),
        ("fd -j 12 -e swift .", "j12"),
        // 13x grep regressions (filesystem/recursive/non-piped searches; piped stdin filters are benign)
        ("grep -rn 'foo' Sources/", "grep"),
        ("grep -E 'a|b' file.txt", "grep"),
        ("/usr/bin/grep -i error app.log", "grep"),
        ("egrep 'foo|bar' src/*.swift", "grep"),
        ("fgrep 'literal' data.txt", "grep"),
        ("grep -R 'TODO' macos/", "grep"),
        ("grep -l 'import' Sources/*.swift", "grep"),
        ("env LC_ALL=C grep 'abc' file.bin", "grep"),
        ("time grep -c 'test' big.log", "grep"),
        ("echo ok || grep 'ERR' app.log", "grep"),
        ("ls | grep -rn 'foo'", "grep"),
        ("echo hi | grep 'foo' app.log", "grep"),
        ("grep --include='*.swift' -r 'M6' .", "grep"),
        // 12x find regressions
        ("find . -name '*.swift'", "find"),
        ("/usr/bin/find Sources -type f", "find"),
        ("find /Users/igayowai/Projects -maxdepth 3 -name '*.json'", "find"),
        ("time find . -name '*.rs'", "find"),
        ("find . -type f -print0 | xargs -0 wc -l", "find"),
        ("cd src && find . -name '*.c'", "find"),
        ("find macos -iname '*test*'", "find"),
        ("nice -n 5 find . -size +10M", "find"),
        ("find . -name '*.o' -delete", "find"),
        ("find Tests -name '*.swift' | head -n 5", "find"),
        ("find . -mtime -1", "find"),
        ("nohup find . -name '*.log'", "find"),
        // 13x internal /tmp, /var/folders, ~/.cache leaks
        ("CARGO_TARGET_DIR=/tmp/target cargo build", "tmp"),
        ("CARGO_TARGET_DIR=~/.cache/cargo-target cargo check", "tmp"),
        ("export TMPDIR=/tmp/mywork", "tmp"),
        ("cargo build --target-dir /tmp/rust-out", "tmp"),
        ("cargo build --target-dir=/Users/igayowai/.cache/target", "tmp"),
        ("swift build --scratch-path /tmp/swift-build", "tmp"),
        ("mktemp -d /tmp/job.XXXXXX", "tmp"),
        ("echo payload > /tmp/big-dump.json", "tmp"),
        ("rg foo . >> /private/tmp/results.txt", "tmp"),
        ("cp -R build /tmp/backup", "tmp"),
        ("mkdir -p ~/.cache/my-heavy-cache", "tmp"),
        ("curl -s https://example.com/a.tar.gz -o /tmp/a.tar.gz", "tmp"),
        ("TMPDIR=/var/folders/xx/yy python3 bench.py", "tmp"),
    ]

    @Test func holdout100CasesMeetFprAndTprGates() {
        #expect(Self.normalCases.count == 50)
        #expect(Self.regressionCases.count == 50)

        // Assert specific mandatory 0% FPR cases
        let mustNeverFlag = [
            "curl -s https://api.github.com/repos/getpaseo/paseo",
            "curl -fsSL http://127.0.0.1:43189/health",
            "open file:///Users/igayowai/Projects/TokenOverlay/README.md",
            "aws s3 ls s3://my-bucket/path/to/file.parquet",
            "mktemp -d '/Volumes/P5 PLUS 2TB/ai-data/tmp/job.XXXXXX'",
            "echo 'm6-run -p cpu -- cargo build -j 12'",
            "ls -la /tmp",
            "git grep -n 'TODO' Sources/",
        ]
        for cmd in mustNeverFlag {
            let cls = M6CommandClassifier.classify(cmd)
            #expect(!cls.isWindowsCommand && !cls.hasAnyRegression, "must not false-positive: \(cmd)")
        }
        // `echo 'm6-run ...'` must NOT count as m6CoordinatorUsed!
        #expect(!M6CommandClassifier.classify("echo 'm6-run -p cpu -- cargo build -j 12'").m6CoordinatorUsed)

        // Windows commands must be detected without false-positiving on URLs
        #expect(M6CommandClassifier.isWindowsCommand("powershell.exe -Command Get-Process"))
        #expect(M6CommandClassifier.isWindowsCommand("cmd /c dir C:\\Users\\test"))
        #expect(!M6CommandClassifier.isWindowsCommand("curl https://example.com/foo"))
        #expect(!M6CommandClassifier.isWindowsCommand("open file:///Users/test/a.txt"))
        #expect(!M6CommandClassifier.isWindowsCommand("aws s3 cp s3://bucket/key ."))

        // 50 normal cases -> FPR <= 2% (at most 1 FP)
        var falsePositives: [String] = []
        for cmd in Self.normalCases {
            let cls = M6CommandClassifier.classify(cmd)
            if cls.hasAnyRegression || cls.isWindowsCommand {
                falsePositives.append(cmd)
            }
        }
        let fpr = Double(falsePositives.count) / Double(Self.normalCases.count)
        #expect(fpr <= 0.02, "FPR \(fpr) exceeded 2%: \(falsePositives)")

        // 50 regression cases -> TPR >= 95% AND 100% on -j 12
        var truePositives = 0
        var j12Total = 0
        var j12Hit = 0
        var missed: [String] = []
        for (cmd, kind) in Self.regressionCases {
            let cls = M6CommandClassifier.classify(cmd)
            if kind == "j12" {
                j12Total += 1
                if cls.fixedJ12Regression { j12Hit += 1 }
            }
            let matched: Bool
            switch kind {
            case "j12": matched = cls.fixedJ12Regression
            case "grep": matched = cls.grepRegression
            case "find": matched = cls.findRegression
            case "tmp": matched = cls.internalTmpLeak
            default: matched = cls.hasAnyRegression
            }
            if matched { truePositives += 1 } else { missed.append("[\(kind)] \(cmd)") }
        }
        let tpr = Double(truePositives) / Double(Self.regressionCases.count)
        #expect(j12Hit == j12Total, "100% TPR required on -j 12 cases (\(j12Hit)/\(j12Total))")
        #expect(tpr >= 0.95, "TPR \(tpr) below 95%: missed \(missed)")
    }

    @Test func commandClassifierEdgeCasesM09() {
        // Quoted env assignment -> MUST detect internalTmpLeak
        let quotedEnv1 = M6CommandClassifier.classify(#"CARGO_TARGET_DIR="/tmp/x" cargo build"#)
        #expect(quotedEnv1.internalTmpLeak)
        let quotedEnv2 = M6CommandClassifier.classify("TMPDIR='/private/tmp/a' python3 run.py")
        #expect(quotedEnv2.internalTmpLeak)

        // Per-segment coordinator scoping: m6-run in segment 1 MUST NOT excuse `-j 12` in segment 2!
        let multiSeg = M6CommandClassifier.classify("m6-run -p search -- rg -j {M6_WORKERS} foo ; cargo build -j 12")
        #expect(multiSeg.m6CoordinatorUsed && multiSeg.fixedJ12Regression)

        // Space-containing external path in inline python MUST NOT false-positive as internalTmpLeak
        let inlineExt = M6CommandClassifier.classify(#"python3 -c 'open("/Volumes/P5 PLUS 2TB/ai-data/tmp/x.py", "w").write("ok")'"#)
        #expect(!inlineExt.internalTmpLeak && !inlineExt.hasAnyRegression)
        // But real /tmp write alongside external path MUST still be caught
        let inlineMixed = M6CommandClassifier.classify(#"python3 -c 'a="/Volumes/P5 PLUS 2TB/ai-data/tmp/x.py"; open("/tmp/leak.txt", "w")'"#)
        #expect(inlineMixed.internalTmpLeak)

        // Heredoc body containing grep/find/-j 12 MUST NOT trigger false positives
        let heredoc = """
        cat <<'EOF' > '/Volumes/P5 PLUS 2TB/ai-data/tmp/note.txt'
        grep -rn foo .
        find . -name '*.swift'
        cargo build -j 12
        EOF
        """
        let hdCls = M6CommandClassifier.classify(heredoc)
        #expect(!hdCls.hasAnyRegression && !hdCls.grepRegression && !hdCls.findRegression && !hdCls.fixedJ12Regression)
    }

    @Test func pipedStdinGrepFilterVsFileSearch() {
        let benignPipedFilters = [
            "launchctl list | grep token",
            "ls -la | grep -i swift",
            "ps aux | grep sccache",
            "git log --oneline | grep fix",
            "otool -L bin | grep IOKit",
            "strings a.out | egrep 'M6|SHM'",
            "launchctl list | grep -e foo -e bar",
            "launchctl list | grep -i -E 'foo|bar' 2>&1",
            "ls -la |& grep -v '^\\.'",
            "ls -la |\n  grep -i swift",
            "ls | grep -- -r",
            "ls | grep -i -e '-r'",
            "ls | grep foo -",
            "ps aux | grep foo | grep -v bar",
            "ls | env LC_ALL=C grep -i foo",
            "ls | grep --color=never -C 2 foo",
        ]
        for cmd in benignPipedFilters {
            let cls = M6CommandClassifier.classify(cmd)
            #expect(!cls.grepRegression && !cls.hasAnyRegression, "piped stdin grep filter must not regress: \(cmd)")
        }

        let trueGrepRegressions = [
            "grep -rn 'foo' Sources/",
            "grep 'foo' file.txt",
            "grep -i 'foo'",
            "cmd || grep 'foo'",
            "cmd && grep 'foo' app.log",
            "cmd ; grep 'foo'",
            "ls | grep -rn 'foo'",
            "ls | grep -R 'foo'",
            "ls | grep --recursive 'foo'",
            "ls | grep -d recurse 'foo'",
            "ls | grep --directories=recurse 'foo'",
            "echo hi | grep 'foo' file.txt",
            "echo hi | grep -e 'foo' file.txt",
            "echo hi | grep -- 'foo' file.txt",
        ]
        for cmd in trueGrepRegressions {
            let cls = M6CommandClassifier.classify(cmd)
            #expect(cls.grepRegression && cls.hasAnyRegression, "file/recursive/non-piped grep must regress: \(cmd)")
        }
    }
}

// MARK: - 7. Sccache Probe, V6 Clamped Delta & Controller Lifecycle

@Suite("M6 Sccache, V6 Safety & Controller")
struct M6ControllerAndProbeTests {
    @Test func sccacheConfigParserValidatesExternalPaths() {
        let valid = """
        # comment
        [build]
        target-dir = "/Volumes/P5 PLUS 2TB/ai-data/cargo/target"
        rustc-wrapper = "/opt/homebrew/bin/sccache"

        [env]
        SCCACHE_DIR = "/Volumes/P5 PLUS 2TB/ai-data/cache/sccache"
        """
        let ok = M6SccacheProbe.parseCargoConfig(valid, daemonRunning: false)
        #expect(ok.configValid && ok.targetDirExternalValid && ok.sccacheConfigured && ok.sccacheDirExternalValid && !ok.daemonRunning)

        let badTarget = """
        [build]
        target-dir = "/tmp/cargo-target"
        rustc-wrapper = "/opt/homebrew/bin/sccache"

        [env]
        SCCACHE_DIR = "/Volumes/P5 PLUS 2TB/ai-data/cache/sccache"
        """
        let bad = M6SccacheProbe.parseCargoConfig(badTarget, daemonRunning: true)
        #expect(!bad.configValid && !bad.targetDirExternalValid && bad.daemonRunning)

        // M10: Prefix spoofing, `..` traversal, and non-sccache wrapper basename MUST be rejected!
        let spoofVolume = """
        [build]
        target-dir = "/Volumes/P5 PLUS 2TB-fake/target"
        rustc-wrapper = "/opt/homebrew/bin/sccache"
        [env]
        SCCACHE_DIR = "/Volumes/P5 PLUS 2TB/ai-data/cache/sccache"
        """
        #expect(!M6SccacheProbe.parseCargoConfig(spoofVolume).targetDirExternalValid)

        let traversal = """
        [build]
        target-dir = "/Volumes/P5 PLUS 2TB/../tmp/target"
        rustc-wrapper = "/opt/homebrew/bin/sccache"
        [env]
        SCCACHE_DIR = "/Volumes/P5 PLUS 2TB/ai-data/cache/sccache"
        """
        #expect(!M6SccacheProbe.parseCargoConfig(traversal).targetDirExternalValid)

        let badWrapper = """
        [build]
        target-dir = "/Volumes/P5 PLUS 2TB/ai-data/cargo/target"
        rustc-wrapper = "/usr/bin/not-sccache"
        [env]
        SCCACHE_DIR = "/Volumes/P5 PLUS 2TB/ai-data/cache/sccache"
        """
        #expect(!M6SccacheProbe.parseCargoConfig(badWrapper).sccacheConfigured)
        #expect(!M6SccacheProbe.parseCargoConfig(badWrapper).configValid)
    }

    @Test func v6ClampedSignedDeltaNeverUnderflows() {
        #expect(CpuTopSampler.clampedSignedMachDelta(500, 100) == 400)
        #expect(CpuTopSampler.clampedSignedMachDelta(100, 500) == 0, "decreasing counter must clamp to 0")
        #expect(CpuTopSampler.clampedSignedMachDelta(UInt64.max, 100) == 0, "negative bit-pattern must clamp to 0")
        #expect(CpuTopSampler.isExcludedUIRenderer(path: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"))
        #expect(CpuTopSampler.isExcludedUIRenderer(path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"))
        #expect(!CpuTopSampler.isExcludedUIRenderer(path: "/opt/homebrew/bin/cargo"))
    }

    @Test func controllerTicksAndPauseResume() throws {
        let dir = try m6TestTempDir("m6-ctrl")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let cargoPath = AppPaths.join(dir, "config.toml")
        try """
        [build]
        target-dir = "/Volumes/P5 PLUS 2TB/ai-data/cargo/target"
        rustc-wrapper = "/opt/homebrew/bin/sccache"
        [env]
        SCCACHE_DIR = "/Volumes/P5 PLUS 2TB/ai-data/cache/sccache"
        """.write(toFile: cargoPath, atomically: true, encoding: .utf8)

        let controller = M6MonitorController(
            shmReader: M6ShmReader(shmName: "/m6_mon_v1", externalSlotDir: dir, fallbackSlotDir: dir),
            sccacheProbe: M6SccacheProbe(configPath: cargoPath),
            paseoAudit: M6PaseoAudit(databasePath: AppPaths.join(dir, "missing.db"))
        )
        var changes = 0
        controller.onChange = { _ in changes += 1 }

        let s1 = controller.tickFastSync()
        #expect(changes == 1)
        #expect(s1.severity == .unknown, "missing paseo.db must stay unknown, never normal")

        controller.pause()
        let beforePause = controller.currentSnapshot
        let sPaused = controller.tickFastSync()
        #expect(sPaused == beforePause)
        controller.resume()
        _ = controller.tickSlowSync()
    }

    @Test func snapshotCapsuleVisuallyEqualFiltersNonVisualAndSubTenthLoadJitter() {
        let t1 = Date(timeIntervalSince1970: 1_800_000_000)
        let t2 = t1.addingTimeInterval(2)
        let base = M6MonitorSnapshot(
            severity: .normal,
            symbol: M6Severity.normal.symbol,
            row1Left: "M6  2/12w",
            row1Right: "L1.8",
            row1RightAlert: false,
            row2Left: "정상",
            row2LeftAlert: false,
            row2Right: "SSD 63G",
            row2RightAlert: false,
            load1: 1.81,
            logicalCores: 12,
            loadSeverity: .normal,
            ssdSeverity: .normal,
            listDetailLines: ["detail A"],
            activeFaults: [],
            updatedAt: t1
        )
        // Non-visual changes (updatedAt, listDetailLines, activeFaults) and 0.02 load1 jitter are visually equal.
        var nonVisual = base
        nonVisual.updatedAt = t2
        nonVisual.listDetailLines = ["detail B"]
        nonVisual.activeFaults = ["minor"]
        nonVisual.load1 = 1.83
        #expect(base.capsuleVisuallyEqual(to: nonVisual))
        #expect(base != nonVisual, "standard Equatable must remain unchanged and detect updatedAt/listDetailLines/load1")

        // 0.1+ load1 change -> visually different.
        var loadMoved = base
        loadMoved.load1 = 1.92
        #expect(!base.capsuleVisuallyEqual(to: loadMoved))

        // nil vs non-nil load1 -> visually different.
        var loadNil = base
        loadNil.load1 = nil
        #expect(!base.capsuleVisuallyEqual(to: loadNil))

        // Alert / severity / row text / logicalCores changes -> visually different.
        var alertChanged = base
        alertChanged.row2RightAlert = true
        #expect(!base.capsuleVisuallyEqual(to: alertChanged))

        var severityChanged = base
        severityChanged.severity = .warning
        #expect(!base.capsuleVisuallyEqual(to: severityChanged))

        var ssdSeverityChanged = base
        ssdSeverityChanged.ssdSeverity = .warning
        #expect(!base.capsuleVisuallyEqual(to: ssdSeverityChanged))

        var loadSeverityChanged = base
        loadSeverityChanged.loadSeverity = .warning
        #expect(!base.capsuleVisuallyEqual(to: loadSeverityChanged))

        var rowChanged = base
        rowChanged.row1Left = "M6  4/12w"
        #expect(!base.capsuleVisuallyEqual(to: rowChanged))

        var coresChanged = base
        coresChanged.logicalCores = 16
        #expect(!base.capsuleVisuallyEqual(to: coresChanged))

        // M12: 12-core reference tick boundary (11.99 vs 12.01 both quantize to 120, yet tick opacity flips 0.55 -> 0.80).
        var belowCores = base
        belowCores.row1Right = "L12.0"
        belowCores.load1 = 11.99
        var aboveCores = belowCores
        aboveCores.load1 = 12.01
        #expect(!belowCores.capsuleVisuallyEqual(to: aboveCores),
                "crossing 12-core reference tick (11.99 -> 12.01) must never suppress redraw")

        // Bar visibility boundary (> 0.05) and full-bar clamp boundary (12 * 1.25 = 15.0).
        var noBar = base
        noBar.row1Right = "L0.1"
        noBar.load1 = 0.05
        var hasBar = noBar
        hasBar.load1 = 0.051
        #expect(!noBar.capsuleVisuallyEqual(to: hasBar), "crossing load1 > 0.05 fill threshold must redraw")

        var beforeClamp = base
        beforeClamp.row1Right = "L15.0"
        beforeClamp.load1 = 14.99
        var atClamp = beforeClamp
        atClamp.load1 = 15.01
        #expect(!beforeClamp.capsuleVisuallyEqual(to: atClamp), "crossing full-bar clamp boundary must redraw")
    }

    @Test("SHM recent burst peak-hold surfaces short runs for 10s, expires cleanly, and aligns fallback dir with uid")
    func recentBurstPeakHoldAndFallbackPath() {
        #expect(M6ShmReader.defaultFallbackSlotDir == "/tmp/m6-slots-\(geteuid())")

        let engine = M6MonitorEngine()
        let t0 = Date(timeIntervalSince1970: 1_770_000_000)
        let t0Ns = UInt64(t0.timeIntervalSince1970 * 1_000_000_000)

        let vm = M6VmSnapshot(available: true, grade: .direct, logicalCores: 12, load1: 2.4, totalRamGiB: 32,
                              availRamGiB: 16.0, pressureLevel: 1, swapoutsDeltaPages: 0, swapoutsDeltaBytes: 0,
                              swapoutWindow10sBytes: 0, timestamp: t0)
        let storage = M6StorageSnapshot(
            rootAvailGiB: 63.0,
            rootTotalGiB: 228.0,
            rootPhysicalBSD: "disk0",
            externalMounted: true,
            externalDevID: 1,
            externalPhysicalBSD: "disk4",
            externalTransport: .usb,
            externalLinkSpeedGbps: 10.0,
            internalLeakDeltaMB: 0.0,
            timestamp: t0
        )
        let audit = M6PaseoAuditSnapshot(available: true, updatedAt: t0)

        // Two short runs finished 3s and 8s ago (6w and 10w) + one stale run 15s ago (12w) + one far-future run (+30s, 12w)
        let shm = M6ShmSnapshot(
            available: true,
            version: 1,
            ringCapacity: 16,
            totalStarted: 850,
            totalFinished: 850,
            recentRuns: [
                M6ShmRingEntry(seq: 2, pid: 101, workers: 12, endUnixNs: t0Ns - 15_000_000_000, profile: "cpu", globalSeq: 1),
                M6ShmRingEntry(seq: 2, pid: 102, workers: 10, endUnixNs: t0Ns - 8_000_000_000, profile: "re", globalSeq: 2),
                M6ShmRingEntry(seq: 2, pid: 103, workers: 6, endUnixNs: t0Ns - 3_000_000_000, profile: "search", globalSeq: 3),
                M6ShmRingEntry(seq: 2, pid: 104, workers: 12, endUnixNs: t0Ns + 30_000_000_000, profile: "cpu", globalSeq: 4),
            ]
        )

        // At t0: peak among valid recent runs (<=10s, >=-5s) is 10w -> "M6  ~10/12w" and .active
        let burst = engine.evaluate(M6EngineInputs(shm: shm, slots: M6SlotsSnapshot(), vm: vm, storage: storage, audit: audit), now: t0)
        #expect(burst.row1Left == "M6  ~10/12w")
        #expect(burst.severity == .active)
        #expect(burst.row2Left == "조율 850회 · 회귀 0")

        // At t0 + 4s: 10w entry is now 12s old (expired), 6w entry is 7s old (active) -> "M6  ~6/12w"
        let decayed = engine.evaluate(M6EngineInputs(shm: shm, slots: M6SlotsSnapshot(), vm: vm, storage: storage, audit: audit), now: t0.addingTimeInterval(4))
        #expect(decayed.row1Left == "M6  ~6/12w")
        #expect(decayed.severity == .active)

        // At t0 + 11s: all valid entries > 10s old (future +30s entry still rejected) -> "M6  0/12w" and .normal
        let expired = engine.evaluate(M6EngineInputs(shm: shm, slots: M6SlotsSnapshot(), vm: vm, storage: storage, audit: audit), now: t0.addingTimeInterval(11))
        #expect(expired.row1Left == "M6  0/12w")
        #expect(expired.severity == .normal)

        // Live active slot takes precedence over recent SHM burst
        let liveSlots = M6SlotsSnapshot(slots: [M6SlotInfo(pid: 200, profile: "cargo", workers: 8, fromFallbackTmp: false)])
        let live = engine.evaluate(M6EngineInputs(shm: shm, slots: liveSlots, vm: vm, storage: storage, audit: audit), now: t0)
        #expect(live.row1Left == "M6  8/12w (1)")
        #expect(live.severity == .active)

        // Unverified audit keeps severity .unknown even during recent burst (epistemic honesty)
        let unverified = engine.evaluate(M6EngineInputs(shm: shm, slots: M6SlotsSnapshot(), vm: vm, storage: storage, audit: nil), now: t0)
        #expect(unverified.row1Left == "M6  ~10/12w")
        #expect(unverified.severity == .unknown)
    }
}
