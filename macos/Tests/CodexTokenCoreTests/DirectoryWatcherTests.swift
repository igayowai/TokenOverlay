import Foundation
import Testing
@testable import CodexTokenCore

@Suite struct DirectoryWatcherChecks {
    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenOverlay-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Polls `condition` up to `timeout` seconds (20 ms step) without blocking a fixed sleep when ready early.
    private static func waitUntil(timeout: TimeInterval = 2.0, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }

    @Test func missingDirectoryStaysUnhealthy() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenOverlay-missing-\(UUID().uuidString)", isDirectory: true)
        let watcher = AppDirectoryWatcher(roots: [missing.path], suffix: ".json")
        defer { watcher.stop() }
        #expect(!watcher.isHealthy)
        #expect(watcher.watchedRoots.isEmpty)
        let snap = watcher.drain()
        #expect(snap.generation == 0 && snap.changedPaths.isEmpty && !snap.mustRescan)
    }

    @Test func receivesCreateAndModifyEventsWithSuffixFilter() throws {
        let root = try Self.makeTempDir("watch-events")
        defer { try? FileManager.default.removeItem(at: root) }

        let watcher = AppDirectoryWatcher(roots: [root.path], suffix: ".json", latency: 0.05)
        defer { watcher.stop() }
        #expect(watcher.isHealthy)

        // Ignore unrelated extension, then create and modify a matching .json file.
        let ignored = root.appendingPathComponent("notes.txt")
        try "hello".write(to: ignored, atomically: true, encoding: .utf8)

        let target = root.appendingPathComponent("agent.json")
        try "{\"v\":1}".write(to: target, atomically: true, encoding: .utf8)

        let resolvedTarget = AppDirectoryWatcher.canonicalPath(target.path)
        var drainedPaths: [String] = []
        var sawGenerationBump = false
        let gotCreate = Self.waitUntil(timeout: 2.0) {
            let peek = watcher.peekGeneration()
            guard peek.generation > 0 else { return false }
            let snap = watcher.drain()
            sawGenerationBump = snap.generation > 0
            drainedPaths.append(contentsOf: snap.changedPaths)
            return drainedPaths.contains(resolvedTarget) || snap.mustRescan
        }
        #expect(gotCreate && sawGenerationBump)
        #expect(!drainedPaths.contains { $0.hasSuffix(".txt") })

        let genAfterCreate = watcher.peekGeneration().generation
        try "{\"v\":2}".write(to: target, atomically: true, encoding: .utf8)
        let gotModify = Self.waitUntil(timeout: 2.0) {
            watcher.peekGeneration().generation > genAfterCreate
        }
        #expect(gotModify)
        let modSnap = watcher.drain()
        #expect(modSnap.generation > genAfterCreate)
        #expect(modSnap.changedPaths.contains(resolvedTarget) || modSnap.mustRescan)

        watcher.stop()
        #expect(!watcher.isHealthy)
        // Idempotent second stop
        watcher.stop()
    }

    @Test func stressCreateEventAndStopTwentyCyclesWithoutCrashOrLeak() throws {
        let root = try Self.makeTempDir("watch-stress")
        defer { try? FileManager.default.removeItem(at: root) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            var current: Int { lock.withLock { value } }
        }

        let deinitCount = Counter()
        for cycle in 0..<20 {
            autoreleasepool {
                let watcher = AppDirectoryWatcher(
                    roots: [root.path],
                    suffix: ".jsonl",
                    latency: 0.02,
                    label: "TokenOverlay.stress.\(cycle)",
                    onStateDeinit: { deinitCount.increment() }
                )
                #expect(watcher.isHealthy)
                let file = root.appendingPathComponent("cycle-\(cycle).jsonl")
                try? "{\"cycle\":\(cycle)}\n".write(to: file, atomically: true, encoding: .utf8)
                _ = watcher.peekGeneration()
                if cycle % 2 == 0 {
                    watcher.stop()
                }
                // Odd cycles rely on `deinit` calling `stop()`.
            }
        }

        let allReleased = Self.waitUntil(timeout: 3.0) {
            deinitCount.current == 20
        }
        #expect(allReleased, "Expected all 20 watcher State instances to deallocate cleanly, got \(deinitCount.current)")
    }

    @Test func paseoSourceFSEventsSkipsIdleWalkAndReflectsNewAgentWithinOneSecond() throws {
        let root = try Self.makeTempDir("paseo-fs")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("paseo-home", isDirectory: true).path
        let sub = AppPaths.join(home, "agents", "proj-a")
        try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: true)

        try PaseoChecks.record("a1", "codex", "gpt-6.2-sol", "2026-12-03T11:00:00Z", "기존 작업")
            .write(toFile: AppPaths.join(sub, "a1.json"), atomically: true, encoding: .utf8)

        var nowTick: TimeInterval = 100
        let source = PaseoSource(
            home: home,
            codexSessions: AppPaths.join(root.path, "no-codex"),
            antigravityHome: AppPaths.join(root.path, "no-agy"),
            claudeProjects: AppPaths.join(root.path, "no-claude"),
            openCodeDatabase: AppPaths.join(root.path, "no-oc.db"),
            clock: { nowTick }
        )
        source.rescanInterval = 3.0
        source.enableFSEvents()
        defer { source.stopFSEvents() }

        // Initial full scan populates cache.
        let initial = source.poll(windowTitle: "기존 작업")
        #expect(initial.front?.id == "a1")
        #expect(source.fullScanCount == 1)

        // Advance well past legacy 3s rescanInterval (< 60s FSEvents fallback): must NOT re-walk.
        nowTick += 10
        _ = source.poll(windowTitle: "기존 작업")
        nowTick += 10
        _ = source.poll(windowTitle: "기존 작업")
        #expect(source.fullScanCount == 1, "Idle polls under healthy FSEvents must skip full directory walks")

        // Create a new .json agent in the subdirectory and confirm incremental pickup within 1s.
        let newFile = AppPaths.join(sub, "a2.json")
        try PaseoChecks.record("a2", "claude", "claude-opus-5-5", "2026-12-03T11:30:00Z", "새 작업")
            .write(toFile: newFile, atomically: true, encoding: .utf8)

        let pickedUp = Self.waitUntil(timeout: 1.0) {
            nowTick += 0.1
            return source.agents().contains { $0.id == "a2" }
        }
        #expect(pickedUp, "New .json file should be reflected automatically via FSEvents within 1 second")
        #expect(source.fullScanCount == 1, "Incremental FSEvents update should avoid a full directory walk")
    }

    @Test func logTailFSEventsSkipsIdleRescanAndReadsAppendedLine() throws {
        let root = try Self.makeTempDir("logtail-fs")
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = root.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let logURL = sub.appendingPathComponent("session.jsonl")
        let line1 = "{\"mark\":1,\"v\":\"first\"}\n"
        try line1.write(to: logURL, atomically: true, encoding: .utf8)

        var nowTick: TimeInterval = 500
        let tail = LogTail(mark: "\"mark\"", clock: { nowTick })
        tail.enableFSEvents(roots: [root])
        defer { tail.stopFSEvents() }

        let since = Date().addingTimeInterval(-3600)
        var readLines: [String] = []
        let firstOK = tail.scan(roots: [root], since: since, forgetQuiet: false) { readLines.append($0) }
        #expect(firstOK)
        #expect(readLines.count == 1)
        #expect(tail.fullScanCount == 1)

        // Subsequent idle scans (< 300s fallback) must skip full directory walk completely.
        nowTick += 30
        let secondOK = tail.scan(roots: [root], since: since.addingTimeInterval(10), forgetQuiet: false) { readLines.append($0) }
        #expect(secondOK)
        #expect(readLines.count == 1)
        #expect(tail.fullScanCount == 1, "Idle LogTail scan with healthy FSEvents should skip rescan")

        // Append a new line to the .jsonl file (and close the descriptor so macOS FSEvents emits ItemModified)
        // and confirm FSEvents triggers reading it.
        do {
            let handle = try FileHandle(forWritingTo: logURL)
            handle.seekToEndOfFile()
            handle.write(Data("{\"mark\":2,\"v\":\"second\"}\n".utf8))
            try handle.close()
        }

        let readSecond = Self.waitUntil(timeout: 2.0) {
            nowTick += 0.1
            _ = tail.scan(roots: [root], since: since.addingTimeInterval(20), forgetQuiet: false) { readLines.append($0) }
            return readLines.count == 2
        }
        #expect(readSecond, "Appended line should be detected via FSEvents and read by LogTail")
        #expect(readLines.last?.contains("\"second\"") == true)
        #expect(tail.fullScanCount == 2)
    }

    @Test func paseoSourceExternalSymlinkFallsBackToPeriodicScan() throws {
        let root = try Self.makeTempDir("paseo-symlink")
        defer { try? FileManager.default.removeItem(at: root) }
        let externalDir = try Self.makeTempDir("paseo-ext-target")
        defer { try? FileManager.default.removeItem(at: externalDir) }

        let home = root.appendingPathComponent("paseo-home", isDirectory: true).path
        let agentsDir = AppPaths.join(home, "agents")
        try FileManager.default.createDirectory(atPath: agentsDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: AppPaths.join(agentsDir, "ext-link"), withDestinationPath: externalDir.path)

        try PaseoChecks.record("e1", "codex", "gpt-6.2-sol", "2026-12-03T11:00:00Z", "외부 링크")
            .write(toFile: AppPaths.join(externalDir.path, "e1.json"), atomically: true, encoding: .utf8)

        var nowTick: TimeInterval = 200
        let source = PaseoSource(
            home: home,
            codexSessions: AppPaths.join(root.path, "no-codex"),
            antigravityHome: AppPaths.join(root.path, "no-agy"),
            claudeProjects: AppPaths.join(root.path, "no-claude"),
            openCodeDatabase: AppPaths.join(root.path, "no-oc.db"),
            clock: { nowTick }
        )
        source.rescanInterval = 3.0
        source.enableFSEvents()
        defer { source.stopFSEvents() }

        #expect(source.agents().map(\.id) == ["e1"])
        #expect(source.fullScanCount == 1)

        // Past rescanInterval (3s), external symlink forces fallback to full scan instead of skipping for 60s.
        nowTick += 5.0
        try PaseoChecks.record("e2", "claude", "claude-opus-5-5", "2026-12-03T11:20:00Z", "외부 추가")
            .write(toFile: AppPaths.join(externalDir.path, "e2.json"), atomically: true, encoding: .utf8)
        let after = source.agents()
        #expect(source.fullScanCount == 2)
        #expect(Set(after.map(\.id)) == ["e1", "e2"])
    }

    @Test func logTailForgetQuietPrunesStaleOffsetsDuringSkippedScan() throws {
        let root = try Self.makeTempDir("logtail-forget")
        defer { try? FileManager.default.removeItem(at: root) }
        let logURL = root.appendingPathComponent("old.jsonl")
        try "{\"mark\":1}\n".write(to: logURL, atomically: true, encoding: .utf8)
        let oldDate = Date().addingTimeInterval(-600)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: logURL.path)

        var nowTick: TimeInterval = 100
        let tail = LogTail(mark: "\"mark\"", clock: { nowTick })
        tail.enableFSEvents(roots: [root])
        defer { tail.stopFSEvents() }

        var count = 0
        #expect(tail.scan(roots: [root], since: oldDate.addingTimeInterval(-60), forgetQuiet: true) { _ in count += 1 })
        #expect(count == 1 && tail.offsets.count == 1 && tail.fullScanCount == 1)

        // Advance `since` past oldDate while idle: scan is skipped (fullScanCount stays 1), yet stale offset is pruned.
        nowTick += 10
        #expect(tail.scan(roots: [root], since: oldDate.addingTimeInterval(60), forgetQuiet: true) { _ in count += 1 })
        #expect(tail.fullScanCount == 1)
        #expect(tail.offsets.isEmpty)
    }

    @Test func watcherAllRequestedRootsWatchedRequiresEveryRootToExist() throws {
        let existing = try Self.makeTempDir("watch-m1-exists")
        defer { try? FileManager.default.removeItem(at: existing) }
        let missing = existing.appendingPathComponent("not-yet-created", isDirectory: true)

        let emptyWatcher = AppDirectoryWatcher(roots: [String](), suffix: ".jsonl")
        defer { emptyWatcher.stop() }
        #expect(!emptyWatcher.isHealthy)
        #expect(!emptyWatcher.allRequestedRootsWatched)

        let partial = AppDirectoryWatcher(roots: [existing.path, missing.path], suffix: ".jsonl")
        defer { partial.stop() }
        #expect(partial.isHealthy)
        #expect(partial.watchedRoots.count == 1)
        #expect(!partial.allRequestedRootsWatched)

        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        let complete = AppDirectoryWatcher(roots: [existing.path, missing.path], suffix: ".jsonl")
        defer { complete.stop() }
        #expect(complete.isHealthy)
        #expect(complete.watchedRoots.count == 2)
        #expect(complete.allRequestedRootsWatched)
    }

    @Test func logTailFSEventsReturnsFalseWhenPrimaryRootBecomesInaccessibleOrDeleted() throws {
        let base = try Self.makeTempDir("logtail-b2")
        defer { try? FileManager.default.removeItem(at: base) }
        let realRoot = base.appendingPathComponent("real", isDirectory: true)
        let linkedRoot = base.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: realRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: realRoot)

        let logURL = realRoot.appendingPathComponent("s.jsonl")
        try "{\"mark\":1}\n".write(to: logURL, atomically: true, encoding: .utf8)

        var nowTick: TimeInterval = 100
        let tail = LogTail(mark: "\"mark\"", clock: { nowTick })
        tail.enableFSEvents(roots: [linkedRoot])
        defer { tail.stopFSEvents() }

        var seen: [String] = []
        #expect(tail.scan(roots: [linkedRoot], since: .distantPast, forgetQuiet: false) { seen.append($0) })
        #expect(seen.count == 1 && tail.fullScanCount == 1)

        // Confirm idle skip works while accessible.
        nowTick += 5
        #expect(tail.scan(roots: [linkedRoot], since: .distantPast, forgetQuiet: false) { seen.append($0) })
        #expect(tail.fullScanCount == 1)

        // Remove the symlink target so the primary root becomes broken/inaccessible: must NOT skip and must return false.
        try FileManager.default.removeItem(at: realRoot)
        nowTick += 5
        let afterDelete = tail.scan(roots: [linkedRoot], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(!afterDelete, "Deleted primary root target must return false rather than skipping with true")
        #expect(tail.fullScanCount == 2)

        // Also test chmod 000 permission-denied directory with direct root.
        let lockedDir = base.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try "{\"mark\":2}\n".write(to: lockedDir.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        let tail2 = LogTail(mark: "\"mark\"", clock: { nowTick })
        tail2.enableFSEvents(roots: [lockedDir])
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
            tail2.stopFSEvents()
        }
        #expect(tail2.scan(roots: [lockedDir], since: .distantPast, forgetQuiet: false) { _ in })
        #expect(tail2.fullScanCount == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: lockedDir.path)
        nowTick += 5
        let afterLock = tail2.scan(roots: [lockedDir], since: .distantPast, forgetQuiet: false) { _ in }
        #expect(!afterLock, "Unreadable primary root must not skip and must return false")
        #expect(tail2.fullScanCount == 2)
    }

    @Test func brokenOrOtherExtensionSymlinksForceHasSymlinksFallback() throws {
        let root = try Self.makeTempDir("symlink-m3")
        defer { try? FileManager.default.removeItem(at: root) }
        let targetTxt = root.appendingPathComponent("target.txt")
        try "plain".write(to: targetTxt, atomically: true, encoding: .utf8)

        // Case 1: broken symlink inside root
        let brokenDir = root.appendingPathComponent("broken-case", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: brokenDir.appendingPathComponent("dangling.json").path,
            withDestinationPath: "/nonexistent/broken-link-target"
        )
        let appBroken = AppPaths.walkFilesWithMeta(under: brokenDir.path, suffix: ".json")
        #expect(appBroken.hasSymlinks)
        let logBroken = try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: brokenDir.path))
        #expect(logBroken.hasSymlinks)

        // Case 2: symlink to different extension inside same root (a.json -> target.txt)
        let aliasDir = root.appendingPathComponent("alias-case", isDirectory: true)
        try FileManager.default.createDirectory(at: aliasDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: aliasDir.appendingPathComponent("a.json"),
            withDestinationURL: targetTxt
        )
        let appAlias = AppPaths.walkFilesWithMeta(under: aliasDir.path, suffix: ".json")
        #expect(appAlias.hasSymlinks)
        let logAlias = try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: aliasDir.path))
        #expect(logAlias.hasSymlinks)

        // Case 3: ClaudeUsage & CodexRateLimits workedRecentlyMeta report hasSymlinks and sawFutureMtime.
        let claudeHome = root.appendingPathComponent("claude-home", isDirectory: true)
        let claudeProjects = claudeHome.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeProjects, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: claudeProjects.appendingPathComponent("broken.link").path,
            withDestinationPath: "/nonexistent/claude-link"
        )
        let futureClaudeLog = claudeProjects.appendingPathComponent("future.jsonl")
        try "{}\n".write(to: futureClaudeLog, atomically: true, encoding: .utf8)
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(60)], ofItemAtPath: futureClaudeLog.path)
        ClaudeUsage.resetWorkedRecentlyCachesForTesting()
        let claudeMeta = ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: claudeHome, window: 180)
        #expect(!claudeMeta.worked && claudeMeta.hasSymlinks && claudeMeta.sawFutureMtime)

        let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
        let codexSessions = codexHome.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: codexSessions, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: codexSessions.appendingPathComponent("alias.json"),
            withDestinationURL: targetTxt
        )
        let futureCodexLog = codexSessions.appendingPathComponent("future.jsonl")
        try "{}\n".write(to: futureCodexLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(60)], ofItemAtPath: futureCodexLog.path)
        CodexRateLimits.resetWorkedRecentlyCachesForTesting()
        let codexMeta = CodexRateLimits.workedRecentlyMeta(now: now, codexHome: codexHome.path, window: 180)
        #expect(!codexMeta.worked && codexMeta.hasSymlinks && codexMeta.sawFutureMtime)
    }

    @Test func logTailRestartAndRootSwitchInvalidateSkipCache() throws {
        let base = try Self.makeTempDir("logtail-m4")
        defer { try? FileManager.default.removeItem(at: base) }
        let rootA = base.appendingPathComponent("rootA", isDirectory: true)
        let rootB = base.appendingPathComponent("rootB", isDirectory: true)
        try FileManager.default.createDirectory(at: rootA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)

        try "{\"mark\":\"A1\"}\n".write(to: rootA.appendingPathComponent("a1.jsonl"), atomically: true, encoding: .utf8)
        try "{\"mark\":\"B1\"}\n".write(to: rootB.appendingPathComponent("b1.jsonl"), atomically: true, encoding: .utf8)

        var nowTick: TimeInterval = 100
        let tail = LogTail(mark: "\"mark\"", clock: { nowTick })
        tail.enableFSEvents(roots: [rootA])
        defer { tail.stopFSEvents() }

        var lines: [String] = []
        #expect(tail.scan(roots: [rootA], since: .distantPast, forgetQuiet: false) { lines.append($0) })
        #expect(lines == ["{\"mark\":\"A1\"}"] && tail.fullScanCount == 1)

        // Stop FSEvents, add a file while stopped, re-enable FSEvents -> must NOT reuse previous skip cache.
        tail.stopFSEvents()
        try "{\"mark\":\"A2\"}\n".write(to: rootA.appendingPathComponent("a2.jsonl"), atomically: true, encoding: .utf8)
        tail.enableFSEvents(roots: [rootA])
        nowTick += 5
        lines.removeAll()
        #expect(tail.scan(roots: [rootA], since: .distantPast, forgetQuiet: false) { lines.append($0) })
        #expect(lines == ["{\"mark\":\"A2\"}"] && tail.fullScanCount == 2)

        // Scan a different root (rootB), then return to rootA -> must NOT skip rootA because lastScannedCanonicalRoots changed.
        nowTick += 5
        lines.removeAll()
        #expect(tail.scan(roots: [rootB], since: .distantPast, forgetQuiet: false) { lines.append($0) })
        #expect(lines == ["{\"mark\":\"B1\"}"] && tail.fullScanCount == 3)

        nowTick += 5
        lines.removeAll()
        #expect(tail.scan(roots: [rootA], since: .distantPast, forgetQuiet: false) { lines.append($0) })
        #expect(tail.fullScanCount == 4)
        #expect(Set(lines) == ["{\"mark\":\"A1\"}", "{\"mark\":\"A2\"}"])

        // PaseoSource stopFSEvents -> file added -> enableFSEvents must invalidate cached full-scan state.
        let paseoHome = base.appendingPathComponent("paseo-m4", isDirectory: true).path
        let paseoSub = AppPaths.join(paseoHome, "agents", "proj")
        try FileManager.default.createDirectory(atPath: paseoSub, withIntermediateDirectories: true)
        try PaseoChecks.record("p1", "codex", "gpt-6.2-sol", "2026-12-03T11:00:00Z", "초기")
            .write(toFile: AppPaths.join(paseoSub, "p1.json"), atomically: true, encoding: .utf8)
        let paseo = PaseoSource(home: paseoHome, clock: { nowTick })
        paseo.rescanInterval = 30.0
        paseo.enableFSEvents()
        defer { paseo.stopFSEvents() }
        #expect(paseo.agents().map(\.id) == ["p1"] && paseo.fullScanCount == 1)

        paseo.stopFSEvents()
        try PaseoChecks.record("p2", "claude", "claude-opus-5-5", "2026-12-03T11:05:00Z", "재시작 후")
            .write(toFile: AppPaths.join(paseoSub, "p2.json"), atomically: true, encoding: .utf8)
        paseo.enableFSEvents()
        nowTick += 1.0
        #expect(Set(paseo.agents().map(\.id)) == ["p1", "p2"])
        #expect(paseo.fullScanCount == 2)
    }

    @Test func logTailForgetQuietSinceRegressionAndIncompleteLinePruning() throws {
        let root = try Self.makeTempDir("logtail-m6")
        defer { try? FileManager.default.removeItem(at: root) }
        let logURL = root.appendingPathComponent("session.jsonl")
        let incompleteURL = root.appendingPathComponent("partial.jsonl")
        let t150 = Date(timeIntervalSince1970: 1_800_000_150)
        try "{\"mark\":\"M6\"}\n".write(to: logURL, atomically: true, encoding: .utf8)
        try "{\"mark\":\"P1\"}\npartial_without_newline".write(to: incompleteURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: t150], ofItemAtPath: logURL.path)
        try FileManager.default.setAttributes([.modificationDate: t150], ofItemAtPath: incompleteURL.path)

        let t100 = Date(timeIntervalSince1970: 1_800_000_100)
        let t120 = Date(timeIntervalSince1970: 1_800_000_120)
        let t200 = Date(timeIntervalSince1970: 1_800_000_200)

        var nowTick: TimeInterval = 500
        let tail = LogTail(mark: "\"mark\"", clock: { nowTick })
        tail.enableFSEvents(roots: [root])
        defer { tail.stopFSEvents() }

        // Step 1: since=100 -> full scan reads both files (partial.jsonl has trailing incomplete line so no lastScannedStamp).
        var seen: [String] = []
        #expect(tail.scan(roots: [root], since: t100, forgetQuiet: true) { seen.append($0) })
        #expect(Set(seen) == ["{\"mark\":\"M6\"}", "{\"mark\":\"P1\"}"])
        #expect(tail.offsets.count == 2 && tail.fullScanCount == 1)

        // Step 2: since=200 (skip path with forgetQuiet) -> prunes BOTH complete and incomplete-line files and updates lastScanSince=200.
        nowTick += 10
        seen.removeAll()
        #expect(tail.scan(roots: [root], since: t200, forgetQuiet: true) { seen.append($0) })
        #expect(tail.fullScanCount == 1, "Advancing since while idle should still use FSEvents skip path")
        #expect(tail.offsets.isEmpty, "Both complete and incomplete-line quiet files must be pruned")

        // Step 3: since=120 (< 200) -> must NOT skip; must perform full rescan to restore files in [120, 200).
        nowTick += 10
        seen.removeAll()
        #expect(tail.scan(roots: [root], since: t120, forgetQuiet: true) { seen.append($0) })
        #expect(tail.fullScanCount == 2, "Regressing since from 200 back to 120 after forgetQuiet must force full rescan")
        #expect(Set(seen) == ["{\"mark\":\"M6\"}", "{\"mark\":\"P1\"}"])
        #expect(tail.offsets.count == 2)
    }

    @Test func isUnsafeSymlinkClassifiesAllFiveCases() throws {
        let base = try Self.makeTempDir("unsafe-symlink-helper")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("root", isDirectory: true)
        let siblingPrefixTrap = base.appendingPathComponent("root-other", isDirectory: true)
        let internalDir = root.appendingPathComponent("real-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: internalDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingPrefixTrap, withIntermediateDirectories: true)

        let internalJsonl = internalDir.appendingPathComponent("real.jsonl")
        let internalTxt = internalDir.appendingPathComponent("real.txt")
        let externalJsonl = siblingPrefixTrap.appendingPathComponent("ext.jsonl")
        try "{}\n".write(to: internalJsonl, atomically: true, encoding: .utf8)
        try "plain\n".write(to: internalTxt, atomically: true, encoding: .utf8)
        try "{}\n".write(to: externalJsonl, atomically: true, encoding: .utf8)

        let linkInternalDir = root.appendingPathComponent("link-dir")
        let linkBroken = root.appendingPathComponent("broken.jsonl")
        let linkExternalDir = root.appendingPathComponent("ext-dir")
        let linkExternalFile = root.appendingPathComponent("ext-file.jsonl")
        let linkMismatched = root.appendingPathComponent("alias-txt.jsonl")
        let linkMatched = root.appendingPathComponent("alias-ok.jsonl")
        let linkNonMatchingFile = root.appendingPathComponent("note.txt")

        try FileManager.default.createSymbolicLink(at: linkInternalDir, withDestinationURL: internalDir)
        try FileManager.default.createSymbolicLink(atPath: linkBroken.path, withDestinationPath: "/nonexistent/target.jsonl")
        try FileManager.default.createSymbolicLink(at: linkExternalDir, withDestinationURL: siblingPrefixTrap)
        try FileManager.default.createSymbolicLink(at: linkExternalFile, withDestinationURL: externalJsonl)
        try FileManager.default.createSymbolicLink(at: linkMismatched, withDestinationURL: internalTxt)
        try FileManager.default.createSymbolicLink(at: linkMatched, withDestinationURL: internalJsonl)
        try FileManager.default.createSymbolicLink(at: linkNonMatchingFile, withDestinationURL: internalTxt)

        let canonicalRoots = [AppDirectoryWatcher.canonicalPath(root.path)]
        let matchTarget: (String) -> Bool = { AppDirent.hasJsonlSuffixIgnoreCase(($0 as NSString).lastPathComponent) }

        #expect(!AppDirectoryWatcher.isUnsafeSymlink(linkInternalDir.path, canonicalRoots: canonicalRoots, linkMatchesSuffix: false, targetMatchesSuffix: matchTarget))
        #expect(AppDirectoryWatcher.isUnsafeSymlink(linkBroken.path, canonicalRoots: canonicalRoots, linkMatchesSuffix: true, targetMatchesSuffix: matchTarget))
        #expect(AppDirectoryWatcher.isUnsafeSymlink(linkExternalDir.path, canonicalRoots: canonicalRoots, linkMatchesSuffix: false, targetMatchesSuffix: matchTarget))
        #expect(AppDirectoryWatcher.isUnsafeSymlink(linkExternalFile.path, canonicalRoots: canonicalRoots, linkMatchesSuffix: true, targetMatchesSuffix: matchTarget))
        #expect(AppDirectoryWatcher.isUnsafeSymlink(linkMismatched.path, canonicalRoots: canonicalRoots, linkMatchesSuffix: true, targetMatchesSuffix: matchTarget))
        #expect(!AppDirectoryWatcher.isUnsafeSymlink(linkMatched.path, canonicalRoots: canonicalRoots, linkMatchesSuffix: true, targetMatchesSuffix: matchTarget))
        #expect(!AppDirectoryWatcher.isUnsafeSymlink(linkNonMatchingFile.path, canonicalRoots: canonicalRoots, linkMatchesSuffix: false, targetMatchesSuffix: matchTarget))
    }

    @Test func logTailInternalDirectorySymlinkEnablesFSEventsSkipAndRescansOnTargetEdit() throws {
        let base = try Self.makeTempDir("logtail-internal-symlink")
        defer { try? FileManager.default.removeItem(at: base) }
        let realProjects = base.appendingPathComponent("real-projects", isDirectory: true)
        let linkedProjects = base.appendingPathComponent("projects", isDirectory: true)
        let targetSub = realProjects.appendingPathComponent("C--Users-Proj", isDirectory: true)
        try FileManager.default.createDirectory(at: targetSub, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedProjects, withDestinationURL: realProjects)
        try FileManager.default.createSymbolicLink(
            at: realProjects.appendingPathComponent("-Users-Proj"),
            withDestinationURL: targetSub
        )

        let logURL = targetSub.appendingPathComponent("session.jsonl")
        try "{\"mark\":1,\"v\":\"initial\"}\n".write(to: logURL, atomically: true, encoding: .utf8)

        let meta = try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: linkedProjects.path))
        #expect(!meta.hasSymlinks, "Valid internal directory symlink inside watched root must not disable FSEvents")
        #expect(meta.files.count == 1)

        var nowTick: TimeInterval = 500
        let tail = LogTail(mark: "\"mark\"", clock: { nowTick })
        tail.enableFSEvents(roots: [linkedProjects])
        defer { tail.stopFSEvents() }

        let since = Date().addingTimeInterval(-3600)
        var readLines: [String] = []
        #expect(tail.scan(roots: [linkedProjects], since: since, forgetQuiet: false) { readLines.append($0) })
        #expect(readLines.count == 1 && tail.fullScanCount == 1)

        // Idle scan with internal directory symlink must skip full directory walk.
        nowTick += 30
        #expect(tail.scan(roots: [linkedProjects], since: since.addingTimeInterval(5), forgetQuiet: false) { readLines.append($0) })
        #expect(tail.fullScanCount == 1, "Internal directory symlink must allow FSEvents idle skipping")

        // Modifying a .jsonl inside the target directory must trigger FSEvents rescan and read the new line.
        do {
            let handle = try FileHandle(forWritingTo: logURL)
            handle.seekToEndOfFile()
            handle.write(Data("{\"mark\":2,\"v\":\"after-edit\"}\n".utf8))
            try handle.close()
        }

        let detected = Self.waitUntil(timeout: 2.0) {
            nowTick += 0.1
            _ = tail.scan(roots: [linkedProjects], since: since.addingTimeInterval(10), forgetQuiet: false) { readLines.append($0) }
            return readLines.count == 2
        }
        #expect(detected, "Editing .jsonl inside internal symlink target directory must trigger FSEvents rescan")
        #expect(readLines.last?.contains("\"after-edit\"") == true)
        #expect(tail.fullScanCount == 2)
    }

    @Test func logTailSymlinkMetaAllFiveCasesAndCrossRoot() throws {
        let base = try Self.makeTempDir("logtail-five-cases")
        defer { try? FileManager.default.removeItem(at: base) }
        let extDir = base.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let extJsonl = extDir.appendingPathComponent("ext.jsonl")
        try "{\"mark\":1}\n".write(to: extJsonl, atomically: true, encoding: .utf8)

        // Case 1: valid internal dir symlink -> hasSymlinks == false
        let c1 = base.appendingPathComponent("c1", isDirectory: true)
        let c1Sub = c1.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: c1Sub, withIntermediateDirectories: true)
        try "{\"mark\":1}\n".write(to: c1Sub.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: c1.appendingPathComponent("alias-dir"), withDestinationURL: c1Sub)
        #expect(try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: c1.path)).hasSymlinks == false)

        // Case 2: broken symlink -> hasSymlinks == true
        let c2 = base.appendingPathComponent("c2", isDirectory: true)
        try FileManager.default.createDirectory(at: c2, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: c2.appendingPathComponent("broken.jsonl").path, withDestinationPath: "/nonexistent/logtail-broken")
        #expect(try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: c2.path)).hasSymlinks == true)

        // Case 3a & 3b: external dir and external file symlink -> hasSymlinks == true
        let c3Dir = base.appendingPathComponent("c3-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: c3Dir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: c3Dir.appendingPathComponent("ext-link"), withDestinationURL: extDir)
        #expect(try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: c3Dir.path)).hasSymlinks == true)

        let c3File = base.appendingPathComponent("c3-file", isDirectory: true)
        try FileManager.default.createDirectory(at: c3File, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: c3File.appendingPathComponent("ext.jsonl"), withDestinationURL: extJsonl)
        #expect(try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: c3File.path)).hasSymlinks == true)

        // Case 4: internal .jsonl -> internal non-.jsonl (alias.jsonl -> real.txt) -> hasSymlinks == true
        let c4 = base.appendingPathComponent("c4", isDirectory: true)
        try FileManager.default.createDirectory(at: c4, withIntermediateDirectories: true)
        let c4Txt = c4.appendingPathComponent("real.txt")
        try "{\"mark\":1}\n".write(to: c4Txt, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: c4.appendingPathComponent("alias.jsonl"), withDestinationURL: c4Txt)
        #expect(try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: c4.path)).hasSymlinks == true)

        // Case 5: internal .jsonl -> internal .jsonl (alias.jsonl -> real.jsonl) -> hasSymlinks == false
        let c5 = base.appendingPathComponent("c5", isDirectory: true)
        try FileManager.default.createDirectory(at: c5, withIntermediateDirectories: true)
        let c5Real = c5.appendingPathComponent("real.jsonl")
        try "{\"mark\":1}\n".write(to: c5Real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: c5.appendingPathComponent("alias.jsonl"), withDestinationURL: c5Real)
        #expect(try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: c5.path)).hasSymlinks == false)

        // Cross-root symlink between sessions and archived_sessions -> hasSymlinks == false when both canonicalRoots are passed.
        let sessions = base.appendingPathComponent("sessions", isDirectory: true)
        let archived = base.appendingPathComponent("archived_sessions", isDirectory: true)
        let archivedDay = archived.appendingPathComponent("2026", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archivedDay, withIntermediateDirectories: true)
        try "{\"mark\":1}\n".write(to: archivedDay.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: sessions.appendingPathComponent("archived-link"), withDestinationURL: archivedDay)
        let bothCanonical = [AppDirectoryWatcher.canonicalPath(sessions.path), AppDirectoryWatcher.canonicalPath(archived.path)]
        #expect(try #require(LogTail.jsonlFilesWithStampCheckedMeta(under: sessions.path, canonicalRoots: bothCanonical)).hasSymlinks == false)
    }

    @Test func claudeAndCodexWorkedRecentlyMetaClassifyAllFiveSymlinkCases() throws {
        let base = try Self.makeTempDir("worked-meta-five-cases")
        defer { try? FileManager.default.removeItem(at: base) }
        let now = Date()
        let oldDate = now.addingTimeInterval(-600)

        let extDir = base.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let extJsonl = extDir.appendingPathComponent("ext.jsonl")
        try "{}\n".write(to: extJsonl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: extJsonl.path)

        func makeOldFile(_ url: URL) throws {
            try "{}\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: url.path)
        }

        // --- ClaudeUsage.workedRecentlyMeta ---
        func makeClaudeCase(_ name: String) throws -> (home: URL, projects: URL) {
            let home = base.appendingPathComponent("claude-\(name)", isDirectory: true)
            let projects = home.appendingPathComponent("projects", isDirectory: true)
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
            return (home, projects)
        }

        // Case 1: valid internal directory symlink -> hasSymlinks == false, and symlink-containing dir is NOT cached empty
        let cl1 = try makeClaudeCase("c1")
        let cl1Target = cl1.projects.appendingPathComponent("C--Real", isDirectory: true)
        try FileManager.default.createDirectory(at: cl1Target, withIntermediateDirectories: true)
        try makeOldFile(cl1Target.appendingPathComponent("old.jsonl"))
        try FileManager.default.createSymbolicLink(at: cl1.projects.appendingPathComponent("-Users-Link"), withDestinationURL: cl1Target)
        ClaudeUsage.resetWorkedRecentlyCachesForTesting()
        let cl1Meta = ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: cl1.home, window: 180)
        #expect(!cl1Meta.worked && !cl1Meta.hasSymlinks)
        // Second call must not treat projects (which contains a symlink) as an empty-dir cache hit.
        let hitsBefore = ClaudeUsage.emptyDirCacheHitsForTesting
        let cl1Meta2 = ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: cl1.home, window: 180)
        #expect(!cl1Meta2.worked && !cl1Meta2.hasSymlinks)
        #expect(ClaudeUsage.emptyDirCacheHitsForTesting == hitsBefore)

        // Case 2: broken symlink -> hasSymlinks == true
        let cl2 = try makeClaudeCase("c2")
        try FileManager.default.createSymbolicLink(atPath: cl2.projects.appendingPathComponent("broken.jsonl").path, withDestinationPath: "/nonexistent/cl-broken")
        ClaudeUsage.resetWorkedRecentlyCachesForTesting()
        #expect(ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: cl2.home, window: 180).hasSymlinks == true)

        // Case 3: external directory & external file symlink -> hasSymlinks == true
        let cl3Dir = try makeClaudeCase("c3-dir")
        try FileManager.default.createSymbolicLink(at: cl3Dir.projects.appendingPathComponent("ext-dir"), withDestinationURL: extDir)
        ClaudeUsage.resetWorkedRecentlyCachesForTesting()
        #expect(ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: cl3Dir.home, window: 180).hasSymlinks == true)

        let cl3File = try makeClaudeCase("c3-file")
        try FileManager.default.createSymbolicLink(at: cl3File.projects.appendingPathComponent("ext.jsonl"), withDestinationURL: extJsonl)
        ClaudeUsage.resetWorkedRecentlyCachesForTesting()
        #expect(ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: cl3File.home, window: 180).hasSymlinks == true)

        // Case 4: internal alias.jsonl -> real.txt -> hasSymlinks == true
        let cl4 = try makeClaudeCase("c4")
        let cl4Txt = cl4.projects.appendingPathComponent("real.txt")
        try makeOldFile(cl4Txt)
        try FileManager.default.createSymbolicLink(at: cl4.projects.appendingPathComponent("alias.jsonl"), withDestinationURL: cl4Txt)
        ClaudeUsage.resetWorkedRecentlyCachesForTesting()
        #expect(ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: cl4.home, window: 180).hasSymlinks == true)

        // Case 5: internal alias.jsonl -> real.jsonl -> hasSymlinks == false, and symlink-only dir is NOT cached empty
        let cl5 = try makeClaudeCase("c5")
        let cl5Real = cl5.projects.appendingPathComponent("real.jsonl")
        let cl5AliasOnlyDir = cl5.projects.appendingPathComponent("alias-only", isDirectory: true)
        try FileManager.default.createDirectory(at: cl5AliasOnlyDir, withIntermediateDirectories: true)
        try makeOldFile(cl5Real)
        try FileManager.default.createSymbolicLink(at: cl5.projects.appendingPathComponent("alias.jsonl"), withDestinationURL: cl5Real)
        try FileManager.default.createSymbolicLink(at: cl5AliasOnlyDir.appendingPathComponent("alias2.jsonl"), withDestinationURL: cl5Real)
        ClaudeUsage.resetWorkedRecentlyCachesForTesting()
        let cl5Meta1 = ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: cl5.home, window: 180)
        #expect(!cl5Meta1.worked && !cl5Meta1.hasSymlinks)
        let cl5HitsBefore = ClaudeUsage.emptyDirCacheHitsForTesting
        let cl5Meta2 = ClaudeUsage.workedRecentlyMeta(now: now, claudeHome: cl5.home, window: 180)
        #expect(!cl5Meta2.worked && !cl5Meta2.hasSymlinks)
        #expect(ClaudeUsage.emptyDirCacheHitsForTesting == cl5HitsBefore, "Directory containing only an internal symlink must never enter emptyDirCache")

        // --- CodexRateLimits.workedRecentlyMeta ---
        func makeCodexCase(_ name: String) throws -> (home: URL, sessions: URL, archived: URL) {
            let home = base.appendingPathComponent("codex-\(name)", isDirectory: true)
            let sessions = home.appendingPathComponent("sessions", isDirectory: true)
            let archived = home.appendingPathComponent("archived_sessions", isDirectory: true)
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
            return (home, sessions, archived)
        }

        // Case 1: valid internal directory symlink (and cross-root sessions -> archived_sessions) -> hasSymlinks == false
        let cx1 = try makeCodexCase("c1")
        let cx1Target = cx1.sessions.appendingPathComponent("2026/12/14", isDirectory: true)
        let cx1ArchTarget = cx1.archived.appendingPathComponent("2026/11", isDirectory: true)
        try FileManager.default.createDirectory(at: cx1Target, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cx1ArchTarget, withIntermediateDirectories: true)
        try makeOldFile(cx1Target.appendingPathComponent("rollout.jsonl"))
        try makeOldFile(cx1ArchTarget.appendingPathComponent("old.jsonl"))
        try FileManager.default.createSymbolicLink(at: cx1.sessions.appendingPathComponent("link-day"), withDestinationURL: cx1Target)
        try FileManager.default.createSymbolicLink(at: cx1.sessions.appendingPathComponent("link-arch"), withDestinationURL: cx1ArchTarget)
        CodexRateLimits.resetWorkedRecentlyCachesForTesting()
        let cx1Meta = CodexRateLimits.workedRecentlyMeta(now: now, codexHome: cx1.home.path, window: 180)
        #expect(!cx1Meta.worked && !cx1Meta.hasSymlinks)

        // Case 2: broken symlink -> hasSymlinks == true
        let cx2 = try makeCodexCase("c2")
        try FileManager.default.createSymbolicLink(atPath: cx2.sessions.appendingPathComponent("broken.jsonl").path, withDestinationPath: "/nonexistent/cx-broken")
        CodexRateLimits.resetWorkedRecentlyCachesForTesting()
        #expect(CodexRateLimits.workedRecentlyMeta(now: now, codexHome: cx2.home.path, window: 180).hasSymlinks == true)

        // Case 3: external directory & external file symlink -> hasSymlinks == true
        let cx3Dir = try makeCodexCase("c3-dir")
        try FileManager.default.createSymbolicLink(at: cx3Dir.sessions.appendingPathComponent("ext-dir"), withDestinationURL: extDir)
        CodexRateLimits.resetWorkedRecentlyCachesForTesting()
        #expect(CodexRateLimits.workedRecentlyMeta(now: now, codexHome: cx3Dir.home.path, window: 180).hasSymlinks == true)

        let cx3File = try makeCodexCase("c3-file")
        try FileManager.default.createSymbolicLink(at: cx3File.sessions.appendingPathComponent("ext.jsonl"), withDestinationURL: extJsonl)
        CodexRateLimits.resetWorkedRecentlyCachesForTesting()
        #expect(CodexRateLimits.workedRecentlyMeta(now: now, codexHome: cx3File.home.path, window: 180).hasSymlinks == true)

        // Case 4: internal alias.jsonl -> real.txt -> hasSymlinks == true
        let cx4 = try makeCodexCase("c4")
        let cx4Txt = cx4.sessions.appendingPathComponent("real.txt")
        try makeOldFile(cx4Txt)
        try FileManager.default.createSymbolicLink(at: cx4.sessions.appendingPathComponent("alias.jsonl"), withDestinationURL: cx4Txt)
        CodexRateLimits.resetWorkedRecentlyCachesForTesting()
        #expect(CodexRateLimits.workedRecentlyMeta(now: now, codexHome: cx4.home.path, window: 180).hasSymlinks == true)

        // Case 5: internal alias.jsonl -> real.jsonl -> hasSymlinks == false
        let cx5 = try makeCodexCase("c5")
        let cx5Real = cx5.sessions.appendingPathComponent("real.jsonl")
        try makeOldFile(cx5Real)
        try FileManager.default.createSymbolicLink(at: cx5.sessions.appendingPathComponent("alias.jsonl"), withDestinationURL: cx5Real)
        CodexRateLimits.resetWorkedRecentlyCachesForTesting()
        #expect(CodexRateLimits.workedRecentlyMeta(now: now, codexHome: cx5.home.path, window: 180).hasSymlinks == false)
    }

    @Test func releaseUnusedMallocDoesNotCrash() {
        AppMemory.releaseUnusedMalloc()
    }
}
