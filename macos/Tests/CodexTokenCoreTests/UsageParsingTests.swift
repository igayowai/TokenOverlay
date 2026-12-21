import Foundation
import Testing
import Security
@testable import CodexTokenCore

/// The answers below copy the shapes seen on this Mac on 2026-12-05 (Codex app-server) and in the Windows
/// overlay's own checks (Claude, OpenCode Go); ids and amounts are made up.
@Suite struct CodexParsing {
    @Test func appServerAnswer() {
        let line = #"{"id":1,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":21,"windowDurationMins":10080,"resetsAt":1796887936},"secondary":null},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":21,"windowDurationMins":10080,"resetsAt":1796887936},"secondary":{"usedPercent":4,"windowDurationMins":300,"resetsAt":1796000000}}}}}"#
        #expect(CodexRateLimits.isAnswer(line))
        let reading = CodexRateLimits.parseAnswer(line)
        #expect(reading.problem == nil)
        #expect(reading.window("주간") == LimitWindow(name: "주간", percent: 21, resetsAt: Date(timeIntervalSince1970: 1796887936)))
        #expect(reading.window("5시간")?.percent == 4)
    }

    @Test func singleSnapshotOnly() {
        let line = #"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1}}}}"#
        let week = CodexRateLimits.parseAnswer(line).window("주간")
        #expect(week?.percent == 100)
        #expect(week?.reached == true)
    }

    @Test func otherLimitIsIgnored() {
        let line = #"{"id":1,"result":{"rateLimits":{"limitId":"other","primary":{"usedPercent":50,"windowDurationMins":10080}}}}"#
        #expect(CodexRateLimits.parseAnswer(line).windows.isEmpty)
    }

    @Test func errorAnswer() {
        let reading = CodexRateLimits.parseAnswer(#"{"id":1,"error":{"code":-32600,"message":"not logged in"}}"#)
        #expect(reading.problem == "Codex 거절: not logged in")
        #expect(reading.windows.isEmpty)
    }

    @Test func notificationsAreNotTheAnswer() {
        #expect(!CodexRateLimits.isAnswer(#"{"id":0,"result":{}}"#))
        #expect(!CodexRateLimits.isAnswer(#"{"method":"account/updated","params":{}}"#))
        #expect(!CodexRateLimits.isAnswer("not json"))
    }

    @Test func requestLines() {
        let lines = CodexRateLimits.requestLines(version: "1.0")
        #expect(lines.count == 3)
        #expect(lines.allSatisfy { JSONSerialization.isValidJSONObject((try? JSONSerialization.jsonObject(with: Data($0.utf8))) ?? 0) })
        #expect(lines[2] == #"{"method":"account/rateLimits/read","id":1}"#)
    }

    @Test func logLine() {
        let line = #"{"timestamp":"2026-12-03T13:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":9.0,"window_minutes":10080,"resets_at":1796887936},"secondary":null}}}"#
        #expect(CodexRateLimits.parseLogLine(line) == [LimitWindow(name: "주간", percent: 9, resetsAt: Date(timeIntervalSince1970: 1796887936), reached: false)])
        #expect(CodexRateLimits.parseLogLine(#"{"payload":{"type":"token_count"}}"#) == nil)
        let reachedLine = #"{"payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":100.0,"window_minutes":10080,"resets_at":1796887936},"secondary":{"used_percent":99.5,"window_minutes":300,"resets_at":1796000000}}}}"#
        let parsed = CodexRateLimits.parseLogLine(reachedLine)
        #expect(parsed?.first?.percent == 100 && parsed?.first?.reached == true)
        #expect(parsed?.last?.percent == 100 && parsed?.last?.reached == false)
    }

    @Test func lastLogReadingTakesTheLastLine() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("to-log-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = #"{"payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":5,"window_minutes":10080}}}}"#
        let second = #"{"payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":7,"window_minutes":10080}}}}"#
        try (first + "\n" + second + "\n" + #"{"payload":{"type":"agent_message"}}"# + "\n").write(to: file, atomically: true, encoding: .utf8)
        #expect(CodexRateLimits.lastLogReading(path: file.path)?.first?.percent == 7)
    }

    @Test func findCLIFromPATH() throws {
        final class ScopedFileManager: FileManager {
            let root: String
            init(root: String) { self.root = root }
            override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
                guard path.hasPrefix(root + "/") else { return false }
                return super.fileExists(atPath: path, isDirectory: isDirectory)
            }
            override func isExecutableFile(atPath path: String) -> Bool {
                path.hasPrefix(root + "/") && super.isExecutableFile(atPath: path)
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("to-codex-bin-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let badDir = (dir as NSString).appendingPathComponent("bad")
        let goodDir = (dir as NSString).appendingPathComponent("good")
        try FileManager.default.createDirectory(atPath: (badDir as NSString).appendingPathComponent("codex"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: goodDir, withIntermediateDirectories: true)
        let cli = (goodDir as NSString).appendingPathComponent("codex")
        try "#!/bin/sh\nexit 0\n".write(toFile: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)

        let fm = ScopedFileManager(root: dir)
        #expect(CodexRateLimits.findCLI(fileManager: fm, environment: ["PATH": "\(badDir):\(goodDir)"]) == cli)
        #expect(CodexRateLimits.findCLI(fileManager: fm, environment: ["PATH": "/nonexistent"]) == nil)
    }

    @Test func workedRecentlyAndLatestLogPathThroughSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("to-codex-act-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let backingSessions = root.appendingPathComponent("backing/sessions/2026/12/14", isDirectory: true)
        let backingArchived = root.appendingPathComponent("backing/archived_sessions", isDirectory: true)
        let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: backingSessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backingArchived, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: codexHome.appendingPathComponent("sessions"),
                                                   withDestinationURL: root.appendingPathComponent("backing/sessions"))
        try FileManager.default.createSymbolicLink(at: codexHome.appendingPathComponent("archived_sessions"),
                                                   withDestinationURL: backingArchived)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldLog = backingSessions.appendingPathComponent("rollout-old.jsonl")
        try "{}\n".write(to: oldLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: oldLog.path)
        #expect(!CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))

        // Future mtime > 5s ahead must be blocked.
        let futureLog = backingArchived.appendingPathComponent("rollout-future.jsonl")
        try "{}\n".write(to: futureLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(30)], ofItemAtPath: futureLog.path)
        #expect(!CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))

        // Remove future log and place a recent log in sessions; verify workedRecently and latestLogPath.
        try FileManager.default.removeItem(at: futureLog)
        let recentLog = backingSessions.appendingPathComponent("rollout-recent.jsonl")
        try "{}\n".write(to: recentLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-30)], ofItemAtPath: recentLog.path)
        #expect(CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))
        #expect(CodexRateLimits.latestLogPath(codexHome: codexHome.path, now: now) == recentLog.resolvingSymlinksInPath().path)

        // Newer archived log wins for latestLogPath.
        let archivedNewer = backingArchived.appendingPathComponent("rollout-archived.jsonl")
        try "{}\n".write(to: archivedNewer, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: archivedNewer.path)
        #expect(CodexRateLimits.latestLogPath(codexHome: codexHome.path, now: now) == archivedNewer.resolvingSymlinksInPath().path)
    }

    @Test func walkLogsFollowsSymlinkedSubdirectoriesWithoutCycles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("to-codex-subsym-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionsMonth = root.appendingPathComponent("codex-home/sessions/2026/12", isDirectory: true)
        let externalDay = root.appendingPathComponent("external/day14", isDirectory: true)
        let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsMonth, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDay, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sessionsMonth.appendingPathComponent("14"), withDestinationURL: externalDay)
        // Cycle back to sessions root must not loop forever.
        try FileManager.default.createSymbolicLink(at: externalDay.appendingPathComponent("loop"),
                                                   withDestinationURL: codexHome.appendingPathComponent("sessions"))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let log = externalDay.appendingPathComponent("rollout-ext.jsonl")
        let limitLine = #"{"payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":100,"window_minutes":10080}}}}"# + "\n"
        try limitLine.write(to: log, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-20)], ofItemAtPath: log.path)

        #expect(CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))
        #expect(CodexRateLimits.latestLogPath(codexHome: codexHome.path, now: now)?.hasSuffix("rollout-ext.jsonl") == true)
        let reading = CodexRateLimits.latestLogReading(codexHome: codexHome.path, now: now)
        #expect(reading?.windows.first?.percent == 100 && reading?.windows.first?.reached == true)
    }

    @Test func latestLogPathAndReadingIgnoreFuturePreferNewerAndFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("to-codex-latest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions/2026/12/14", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)

        func limitLine(_ percent: Int) -> String {
            #"{"payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(percent),"window_minutes":10080}}}}"#
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Old preferred log (e.g. stale desktop chat log).
        let oldPreferred = sessions.appendingPathComponent("rollout-old-desktop.jsonl")
        try (limitLine(12) + "\n").write(to: oldPreferred, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: oldPreferred.path)

        // Newer rollout log (e.g. Paseo session) with fresher limits.
        let newerValid = sessions.appendingPathComponent("rollout-paseo-valid.jsonl")
        try (limitLine(34) + "\n").write(to: newerValid, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60)], ofItemAtPath: newerValid.path)

        // Even newer rollout log without rate_limits (e.g. freshly started session).
        let newestEmpty = sessions.appendingPathComponent("rollout-newest-nolimits.jsonl")
        try (#"{"payload":{"type":"agent_message"}}"# + "\n").write(to: newestEmpty, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: newestEmpty.path)

        // Bogus future-mtime (+3600s) log must be ignored by both latestLogPath and latestLogReading.
        let futureLog = sessions.appendingPathComponent("rollout-future.jsonl")
        try (limitLine(99) + "\n").write(to: futureLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(3600)], ofItemAtPath: futureLog.path)

        #expect(CodexRateLimits.latestLogPath(codexHome: root.path, now: now) == newestEmpty.resolvingSymlinksInPath().path)

        // latestLogReading ignores futureLog, skips newestEmpty (no limits), overrides stale oldPreferred, and picks newerValid.
        let reading = CodexRateLimits.latestLogReading(preferredPath: oldPreferred.path, codexHome: root.path, now: now)
        #expect(reading?.path == newerValid.resolvingSymlinksInPath().path)
        #expect(reading?.windows.first?.percent == 34)
        #expect(reading?.written == now.addingTimeInterval(-60))
    }

    @Test func lastLogReadingHandlesKoreanUTF8CutAcrossTailBoundary() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("to-codex-utf8-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        // Each Korean syllable is 3 UTF-8 bytes; repeat enough to exceed tailBytes and cut mid-character.
        let prefixLine = #"{"note":""# + String(repeating: "한글테스트", count: 80) + "\"}\n"
        let limitLine = #"{"payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":42,"window_minutes":10080}}}}"# + "\n"
        let fullData = Data((prefixLine + limitLine).utf8)
        try fullData.write(to: file)

        // Pick tailBytes values that land across byte boundaries inside 3-byte Korean UTF-8 sequences in prefixLine.
        let limitBytes = Data(limitLine.utf8).count
        var hitMidUTF8 = false
        for extra in 1...10 {
            let tail = limitBytes + extra
            let start = fullData.count - tail
            #expect(start > 0)
            if String(data: fullData[start...], encoding: .utf8) == nil { hitMidUTF8 = true }
            let windows = CodexRateLimits.lastLogReading(path: file.path, tailBytes: tail)
            #expect(windows?.first?.percent == 42)
        }
        #expect(hitMidUTF8)
    }

    @Test func askTimeoutKillsHangingCLI() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("to-codex-ask-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cli = dir.appendingPathComponent("fake-codex")
        try "#!/bin/sh\nsleep 10\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        #expect(CodexRateLimits.ask(cli: cli.path, workFolder: dir.appendingPathComponent("work"), version: "1.0", timeout: 0.2) == nil)
    }
}

@Suite struct ClaudeParsing {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func usageAnswer() {
        let json = #"{"five_hour":{"utilization":10.0,"resets_at":"2026-12-05T08:00:00+00:00"},"seven_day":{"utilization":22.0,"resets_at":"2026-12-10T10:59:59.5+00:00"},"seven_day_opus":null}"#
        let windows = ClaudeUsage.parseUsage(json)
        #expect(windows?.map(\.name) == ["5시간", "주간"])
        #expect(windows?.last?.percent == 22)
        #expect(windows?.last?.resetsAt != nil)
    }

    @Test func halfRoundsToEvenLikeWindows() {
        #expect(ClaudeUsage.parseUsage(#"{"seven_day":{"utilization":22.5}}"#)?.first?.percent == 22)
        #expect(ClaudeUsage.parseUsage(#"{"seven_day":{"utilization":23.5}}"#)?.first?.percent == 24)
    }

    @Test func limitsListShape() {
        let windows = ClaudeUsage.parseUsage(#"{"limits":[{"kind":"session","percent":3},{"kind":"weekly_all","percent":40,"resets_at":"2026-12-10T11:00:00Z"}]}"#)
        #expect(windows == [LimitWindow(name: "주간", percent: 40, resetsAt: JSONValue.isoDate("2026-12-10T11:00:00Z"))])
    }

    @Test func isoDateFastPathMatchesFoundation() {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        let samples = [
            "2026-12-15T13:45:22Z",
            "2026-12-15T13:45:22.125Z",
            "2026-12-15T22:45:22.987654+09:00",
            "2024-02-29T23:59:59.5-07:00",
            "1970-01-01T00:00:00Z",
            "2026-12-15T00:00:00+0900",
        ]
        for s in samples {
            let expected = frac.date(from: s) ?? plain.date(from: s)
            let actual = JSONValue.isoDate(s)
            #expect(actual != nil && expected != nil, "failed to parse \(s)")
            if let a = actual, let e = expected {
                #expect(abs(a.timeIntervalSince1970 - e.timeIntervalSince1970) < 0.001, "mismatch for \(s): \(a) vs \(e)")
            }
        }
        #expect(JSONValue.isoDate("2026-13-40T00:00:00Z") == nil)
        #expect(JSONValue.isoDate("not-a-date") == nil)
        #expect(JSONValue.isoDate("") == nil)
    }

    @Test func unknownShapeIsNoReading() {
        #expect(ClaudeUsage.parseUsage(#"{"five_hour":{"utilization":10}}"#) == nil)
        #expect(ClaudeUsage.parseUsage("<html>") == nil)
    }

    @Test func tokenStillValid() {
        let expires = Int64(now.timeIntervalSince1970 * 1000) + 3_600_000
        let token = ClaudeUsage.readToken(#"{"claudeAiOauth":{"accessToken":"abc","refreshToken":"r","expiresAt":\#(expires)}}"#, now: now)
        #expect(token.value == "abc")
        #expect(token.expiresAtMs == expires)
    }

    @Test func tokenAboutToExpire() {
        let expires = Int64(now.timeIntervalSince1970 * 1000) + 10_000
        let token = ClaudeUsage.readToken(#"{"claudeAiOauth":{"accessToken":"abc","expiresAt":\#(expires)}}"#, now: now)
        #expect(token.value == nil)
        #expect(token.problem == ClaudeUsage.expired)
    }

    @Test func noLogin() {
        #expect(ClaudeUsage.readToken(#"{"other":{}}"#, now: now).problem == ClaudeUsage.noLogin)
        #expect(ClaudeUsage.readToken("garbage", now: now).problem == "로그인 정보 형식 오류")
        #expect(ClaudeUsage.fetch(now: now, credentials: { nil }).problem == ClaudeUsage.noLogin)
    }

    @Test func renewalStepsStopWhenTokenChanges() {
        var expiry: Int64 = Int64(now.timeIntervalSince1970 * 1000) + 60_000
        var ran: [[String]] = []
        let note = ClaudeUsage.renewIfNeeded(now: now, readExpiry: { expiry }, run: { arguments, _ in
            ran.append(arguments)
            expiry += 8 * 3_600_000
        })
        #expect(ran == [ClaudeUsage.statusCommand])
        #expect(note?.hasSuffix("토큰 갱신됨 (auth status)") == true)
    }

    @Test func renewalTriesTinyRequestThenGivesUp() {
        let expiry: Int64 = Int64(now.timeIntervalSince1970 * 1000) + 60_000
        var ran: [[String]] = []
        let note = ClaudeUsage.renewIfNeeded(now: now, readExpiry: { expiry }, run: { arguments, _ in ran.append(arguments) })
        #expect(ran == [ClaudeUsage.statusCommand, ClaudeUsage.tinyRequest])
        #expect(note?.contains("갱신 실패") == true)
    }

    @Test func noRenewalWhenFarFromExpiry() {
        var ran = 0
        let expiry: Int64 = Int64(now.timeIntervalSince1970 * 1000) + 3_600_000
        #expect(ClaudeUsage.renewIfNeeded(now: now, readExpiry: { expiry }, run: { _, _ in ran += 1 }) == nil)
        #expect(ran == 0)
    }

    @Test func forcedRenewalRespectsGateAndStopsOnTokenChange() {
        var next = Date.distantPast
        var key = "tokA|100"
        var ran: [[String]] = []
        let first = ClaudeUsage.renewForced(now: now, next: &next, readTokenKey: { key }, run: { args, _ in
            ran.append(args)
            key = "tokB|200"
        })
        #expect(first.attempted && first.renewed && ran == [ClaudeUsage.statusCommand])
        #expect(first.note?.hasSuffix("토큰 갱신됨 (auth status)") == true)
        // Within 30 minutes, gate blocks another forced renewal.
        let blocked = ClaudeUsage.renewForced(now: now.addingTimeInterval(60), next: &next, readTokenKey: { key }, run: { args, _ in
            ran.append(args)
        })
        #expect(!blocked.attempted && !blocked.renewed && ran.count == 1)
        // After 30 minutes, falls through statusCommand -> tinyRequest when token unchanged.
        ran.removeAll()
        let second = ClaudeUsage.renewForced(now: now.addingTimeInterval(ClaudeUsage.renewRetry + 1), next: &next, readTokenKey: { key }, run: { args, _ in
            ran.append(args)
        })
        #expect(second.attempted && !second.renewed && ran == [ClaudeUsage.statusCommand, ClaudeUsage.tinyRequest])
        #expect(second.note?.contains("갱신 실패") == true)
    }

    @Test func findCLIDesktopAndPATH() throws {
        final class ScopedFileManager: FileManager {
            let root: String
            init(root: String) { self.root = root }
            override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
                guard path.hasPrefix(root + "/") else { return false }
                return super.fileExists(atPath: path, isDirectory: isDirectory)
            }
            override func isExecutableFile(atPath path: String) -> Bool {
                path.hasPrefix(root + "/") && super.isExecutableFile(atPath: path)
            }
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("to-claude-cli-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let desktopDir = home.appendingPathComponent("Library/Application Support/Claude/claude-code/2.1.10/b1/claude.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)
        let desktopCLI = desktopDir.appendingPathComponent("claude")
        try "#!/bin/sh\nexit 0\n".write(to: desktopCLI, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: desktopCLI.path)

        let fm = ScopedFileManager(root: root.path)
        // Desktop bundle found when PATH has no claude.
        #expect(ClaudeUsage.findCLI(home: home, fileManager: fm, environment: ["PATH": "/nonexistent"]) == desktopCLI.path)

        // Executable in PATH takes precedence over Desktop bundle, while a directory named claude is skipped.
        let badDir = root.appendingPathComponent("bad", isDirectory: true)
        let goodDir = root.appendingPathComponent("good", isDirectory: true)
        try FileManager.default.createDirectory(at: badDir.appendingPathComponent("claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: goodDir, withIntermediateDirectories: true)
        let pathCLI = goodDir.appendingPathComponent("claude")
        try "#!/bin/sh\nexit 0\n".write(to: pathCLI, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pathCLI.path)
        #expect(ClaudeUsage.findCLI(home: home, fileManager: fm, environment: ["PATH": "\(badDir.path):\(goodDir.path)"]) == pathCLI.path)
    }

    @Test func workedRecentlyHonorsConfigDirSymlinkAndFutureGuard() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("to-claude-act-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let backingProjects = root.appendingPathComponent("backing/projects/projA", isDirectory: true)
        let configDir = root.appendingPathComponent("custom-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: backingProjects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: configDir.appendingPathComponent("projects"),
                                                   withDestinationURL: root.appendingPathComponent("backing/projects"))

        let env = ["CLAUDE_CONFIG_DIR": configDir.path]
        let log = backingProjects.appendingPathComponent("session.jsonl")
        try "{}\n".write(to: log, atomically: true, encoding: .utf8)

        // Stale log -> false
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-300)], ofItemAtPath: log.path)
        #expect(!ClaudeUsage.workedRecently(now: now, environment: env, window: 180))

        // Future mtime > 5s ahead -> blocked (false)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(30)], ofItemAtPath: log.path)
        #expect(!ClaudeUsage.workedRecently(now: now, environment: env, window: 180))

        // Recent log within window -> true (through CLAUDE_CONFIG_DIR + symlinked projects)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-45)], ofItemAtPath: log.path)
        #expect(ClaudeUsage.workedRecently(now: now, environment: env, window: 180))
    }

    @Test func workedRecentlyFollowsSymlinkedSubdirectoriesWithoutCycles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("to-claude-subsym-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let claudeHome = root.appendingPathComponent("claude-home", isDirectory: true)
        let projects = claudeHome.appendingPathComponent("projects", isDirectory: true)
        let externalProj = root.appendingPathComponent("external/proj-linked", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalProj, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: projects.appendingPathComponent("linked-proj"), withDestinationURL: externalProj)
        // Cycle back to projects root must terminate cleanly.
        try FileManager.default.createSymbolicLink(at: externalProj.appendingPathComponent("loop"), withDestinationURL: projects)

        let log = externalProj.appendingPathComponent("session.jsonl")
        try "{}\n".write(to: log, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-300)], ofItemAtPath: log.path)
        #expect(!ClaudeUsage.workedRecently(now: now, claudeHome: claudeHome, window: 180))

        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-20)], ofItemAtPath: log.path)
        #expect(ClaudeUsage.workedRecently(now: now, claudeHome: claudeHome, window: 180))
    }

    @Test func workedRecentlySkipsNonJsonlUsesApfsEmptyDirCacheAndInvalidatesOnNewJsonl() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("to-claude-apfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let claudeHome = root.appendingPathComponent("claude-home", isDirectory: true)
        let projects = claudeHome.appendingPathComponent("projects", isDirectory: true)
        let proj = projects.appendingPathComponent("proj-main", isDirectory: true)
        let toolResults = proj.appendingPathComponent("tool-results", isDirectory: true)
        let memoryDir = proj.appendingPathComponent("memory", isDirectory: true)
        let extDir = root.appendingPathComponent("ext-sym", isDirectory: true)
        try FileManager.default.createDirectory(at: toolResults, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: memoryDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        // Populate many non-.jsonl files with recent mtimes (must all be skipped as non-matches).
        for i in 0..<250 {
            let f = toolResults.appendingPathComponent("result-\(i).txt")
            try "data".write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-5)], ofItemAtPath: f.path)
        }
        try "{}".write(to: memoryDir.appendingPathComponent("notes.json"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-5)],
                                              ofItemAtPath: memoryDir.appendingPathComponent("notes.json").path)

        // Symlinked file (stale) + symlinked directory with cycle.
        let extLog = extDir.appendingPathComponent("linked-session.JSONL")
        try "{}\n".write(to: extLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: extLog.path)
        try FileManager.default.createSymbolicLink(at: proj.appendingPathComponent("sym-file.JSONL"), withDestinationURL: extLog)
        try FileManager.default.createSymbolicLink(at: proj.appendingPathComponent("sym-dir"), withDestinationURL: extDir)
        try FileManager.default.createSymbolicLink(at: extDir.appendingPathComponent("cycle"), withDestinationURL: proj)

        // First pass scans tool-results & memory and caches them as empty of .jsonl/subdirs/symlinks.
        #expect(!ClaudeUsage.workedRecently(now: now, claudeHome: claudeHome, window: 180))

        // Second pass hits the APFS empty-dir cache for tool-results & memory.
        let hitsBefore = ClaudeUsage.emptyDirCacheHitsForTesting
        #expect(!ClaudeUsage.workedRecently(now: now, claudeHome: claudeHome, window: 180))
        #expect(ClaudeUsage.emptyDirCacheHitsForTesting >= hitsBefore + 2,
                "directories with 0 .jsonl/subdirs/symlinks must hit APFS empty-dir cache on repeat scan")

        // Creating a new .jsonl inside previously cached empty directory updates its APFS mtime/ctime and invalidates cache.
        let newLog = memoryDir.appendingPathComponent("fresh-session.jsonl")
        try "{}\n".write(to: newLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: newLog.path)
        #expect(ClaudeUsage.workedRecently(now: now, claudeHome: claudeHome, window: 180),
                "creating a .jsonl inside a previously empty dir must immediately invalidate APFS cache")

        // Repeat call hits O(1) lastHitPathByRoot shortcut, then deleting the file falls back cleanly to false.
        #expect(ClaudeUsage.workedRecently(now: now, claudeHome: claudeHome, window: 180))
        try FileManager.default.removeItem(at: newLog)
        #expect(!ClaudeUsage.workedRecently(now: now, claudeHome: claudeHome, window: 180))
    }

    @Test func codexWorkedRecentlyHandlesNoiseFilesSymlinksCyclesAndCacheInvalidation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("to-codex-apfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
        let dayDir = codexHome.appendingPathComponent("sessions/2026/12/15", isDirectory: true)
        let noiseDir = codexHome.appendingPathComponent("sessions/2026/12/noise", isDirectory: true)
        let extDir = root.appendingPathComponent("ext-codex", isDirectory: true)
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: noiseDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        for i in 0..<120 {
            let f = noiseDir.appendingPathComponent("artifact-\(i).bin")
            try "x".write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-5)], ofItemAtPath: f.path)
        }
        try FileManager.default.createSymbolicLink(at: dayDir.appendingPathComponent("sym-ext"), withDestinationURL: extDir)
        try FileManager.default.createSymbolicLink(at: extDir.appendingPathComponent("loop"), withDestinationURL: codexHome.appendingPathComponent("sessions"))

        #expect(!CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))
        #expect(!CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))

        // New .jsonl created inside previously-empty noiseDir invalidates empty-dir cache immediately.
        let rollout = noiseDir.appendingPathComponent("rollout-new.jsonl")
        try "{}\n".write(to: rollout, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-15)], ofItemAtPath: rollout.path)
        #expect(CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))

        // Delete cached hit -> falls back cleanly; then fresh symlinked .jsonl file hits true.
        try FileManager.default.removeItem(at: rollout)
        #expect(!CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))

        let extRollout = extDir.appendingPathComponent("linked.JSONL")
        try "{}\n".write(to: extRollout, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: extRollout.path)
        #expect(CodexRateLimits.workedRecently(now: now, codexHome: codexHome.path, window: 180))
    }
}

@Suite struct OpenCodeGoParsing {
    @Test func usageAnswer() {
        let json = #"{"usage":{"rolling":{"status":"ok","percent":12.5,"resetsAt":"2026-12-05T05:00:00.000Z"},"weekly":{"status":"ok","percent":30},"monthly":{"status":"limited","percent":100,"resetsAt":"2026-12-31T00:00:00Z"}}}"#
        let windows = OpenCodeGo.parse(json)
        #expect(windows?.map(\.name) == ["5시간", "주간", "월간"])
        #expect(windows?[0].percent == 13)   // away from zero, as on Windows
        #expect(windows?[0].resetsAt != nil)
        #expect(windows?[1].reached == false)
        #expect(windows?[2].reached == true)
    }

    @Test func unknownShape() {
        #expect(OpenCodeGo.parse(#"{"data":[]}"#) == nil)
        #expect(OpenCodeGo.parse(#"{"usage":{}}"#) == nil)
    }

    @Test func keyShapes() {
        #expect(GoKeys.looksLikeKey("sk-abcdefghijklmnop"))
        #expect(!GoKeys.looksLikeKey("short"))
        #expect(!GoKeys.looksLikeKey("sk-abc def ghij"))
        #expect(!GoKeys.looksLikeKey("sk-abc\"defghij"))
        #expect(!GoKeys.looksLikeKey("sk-abc\\defghij"))
        #expect(GoKeys.safeName("OpenCode Go 2"))
        #expect(!GoKeys.safeName("OpenCode \"Go"))
        #expect(GoKeys.saveStatus("OpenCode Go 검사", key: "bad key") == errSecParam)
    }

    @Test func keyNames() {
        #expect(GoKeys.nextName(existing: []) == "OpenCode Go")
        #expect(GoKeys.nextName(existing: ["OpenCode Go"]) == "OpenCode Go 2")
        #expect(GoKeys.nextName(existing: ["OpenCode Go", "OpenCode Go 2"]) == "OpenCode Go 3")
    }
}

@Suite struct Formatting {
    @Test func untilMatchesWindows() {
        #expect(UsageFormat.until(-5) == "곧")
        #expect(UsageFormat.until(39 * 60 + 1) == "40분")
        #expect(UsageFormat.until(2 * 3600 + 1) == "3시간")
        #expect(UsageFormat.until(31 * 3600) == "31시간")
        #expect(UsageFormat.until(9.5 * 86400) == "9일")
    }

    @Test func windowNames() {
        #expect(UsageFormat.windowName(minutes: 10080) == "주간")
        #expect(UsageFormat.windowName(minutes: 300) == "5시간")
        #expect(UsageFormat.windowName(minutes: 43200) == "월간")
    }

    @Test func failedRefreshKeepsNumbers() {
        let old = UsageReading(windows: [LimitWindow(name: "주간", percent: 10, resetsAt: nil)], readAt: Date(timeIntervalSince1970: 1))
        let merged = old.merged(with: UsageReading(problem: "조회 실패"))
        #expect(merged.window("주간")?.percent == 10)
        #expect(merged.problem == "조회 실패")
        let fresh = old.merged(with: UsageReading(windows: [LimitWindow(name: "주간", percent: 11, resetsAt: nil)]))
        #expect(fresh.window("주간")?.percent == 11)
        #expect(fresh.problem == nil)
    }

    @Test func menuLine() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let line = UsageFormat.line(LimitWindow(name: "주간", percent: 21, resetsAt: now.addingTimeInterval(6.2 * 86400)), now: now)
        #expect(line.hasPrefix("주간 21% · 6일 뒤 초기화 ("))
    }
}
