import Foundation
import Testing
@testable import CodexTokenCore

// The earlier XCTest checks of this monitor (they did not run with the Command Line Tools) plus the Windows
// TurnChecks.cs monitor checks: continuation files, restart, grown file with the same write time, bug report,
// codex_work_desktop.
@Suite struct TokenLogMonitorChecks {
    static func tokenEvent(totalTokens: Int64) -> String {
        #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(totalTokens),"input_tokens":10000,"cached_input_tokens":7000,"output_tokens":2345,"reasoning_output_tokens":345},"last_token_usage":{"total_tokens":2048},"model_context_window":128000}}}"#
    }

    @discardableResult
    static func makeSession(_ root: TempFolder, threadID: String, totalTokens: Int64) throws -> URL {
        let directory = root.url.appendingPathComponent("sessions/2026/07/18", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("rollout-2026-07-18T00-00-00-\(threadID).jsonl")
        try [#"{"type":"session_meta","payload":{"originator":"Codex Desktop","source":"vscode"}}"#,
             tokenEvent(totalTokens: totalTokens)].joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func parsesSyntheticTokenSnapshot() throws {
        let root = try TempFolder()
        let threadID = "11111111-2222-3333-4444-555555555555"
        let url = try Self.makeSession(root, threadID: threadID, totalTokens: 12_345)
        let snapshot = TokenLogMonitor(sessionRoot: root.path).poll(forceFullScan: true)
        #expect(snapshot?.threadID == threadID && snapshot?.totalTokens == 12_345 && snapshot?.inputTokens == 10_000)
        #expect(snapshot?.cachedInputTokens == 7_000 && snapshot?.uncachedInputTokens == 3_000 && snapshot?.outputTokens == 2_345)
        #expect(snapshot?.reasoningOutputTokens == 345 && snapshot?.contextUsedTokens == 2_048 && snapshot?.contextWindowTokens == 128_000)
        #expect(snapshot.map { URL(fileURLWithPath: $0.logPath).resolvingSymlinksInPath().path } == url.resolvingSymlinksInPath().path)
    }

    @Test func preferredIdleThreadSwitchesWithoutLogUpdate() throws {
        let root = try TempFolder()
        let idle = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", newest = "11111111-2222-3333-4444-555555555555"
        let idleURL = try Self.makeSession(root, threadID: idle, totalTokens: 1_000)
        let newestURL = try Self.makeSession(root, threadID: newest, totalTokens: 9_000)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: idleURL.path)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: newestURL.path)
        let monitor = TokenLogMonitor(sessionRoot: root.path)
        #expect(monitor.poll(forceFullScan: true)?.threadID == newest)
        monitor.preferredThreadID = idle
        let idleSnapshot = monitor.poll(forceFullScan: true)
        #expect(idleSnapshot?.threadID == idle && idleSnapshot?.totalTokens == 1_000)
        monitor.preferredThreadID = nil
        #expect(monitor.poll(forceFullScan: true)?.threadID == newest)
    }

    @Test func pinnedTaskIgnoresPreferredSwitchUntilUnlocked() throws {
        let root = try TempFolder()
        let a = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", b = "11111111-2222-3333-4444-555555555555"
        let urlA = try Self.makeSession(root, threadID: a, totalTokens: 1_000)
        let urlB = try Self.makeSession(root, threadID: b, totalTokens: 2_000)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: urlA.path)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: urlB.path)
        let monitor = TokenLogMonitor(sessionRoot: root.path)
        #expect(monitor.poll(forceFullScan: true)?.threadID == a)
        monitor.pinActiveSession = true
        monitor.preferredThreadID = b
        #expect(monitor.poll(forceFullScan: true)?.threadID == a)
        monitor.pinActiveSession = false
        #expect(monitor.poll(forceFullScan: true)?.threadID == b)
    }

    @Test func pinThreadIDLocksTargetEvenAfterPreferredOrActiveChanged() throws {
        let root = try TempFolder()
        let a = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", b = "11111111-2222-3333-4444-555555555555"
        let urlA = try Self.makeSession(root, threadID: a, totalTokens: 1_000)
        let urlB = try Self.makeSession(root, threadID: b, totalTokens: 2_000)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: urlA.path)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: urlB.path)

        let monitor = TokenLogMonitor(sessionRoot: root.path)
        // Monitor starts on B (e.g. an in-flight poll already switched to B right before pinning A).
        #expect(monitor.poll(forceFullScan: true)?.threadID == b)

        monitor.pin(threadID: a)
        #expect(monitor.pinActiveSession && monitor.pinnedThreadID == a)
        monitor.preferredThreadID = b
        let pinnedSnap = monitor.poll(forceFullScan: true)
        #expect(pinnedSnap?.threadID == a && pinnedSnap?.totalTokens == 1_000,
                "pin(threadID:) locks to the specified thread even when active/preferred is another thread")

        // Writing new tokens to B must NOT steal focus from pinned thread A.
        try append(urlB.path, "\n" + Self.tokenEvent(totalTokens: 9_999))
        #expect(monitor.poll(forceFullScan: true)?.threadID == a)

        // Unpinning via pin(threadID: nil) resumes following preferredThreadID (B).
        monitor.pin(threadID: nil)
        #expect(!monitor.pinActiveSession && monitor.pinnedThreadID == nil)
        let unpinnedSnap = monitor.poll(forceFullScan: true)
        #expect(unpinnedSnap?.threadID == b && unpinnedSnap?.totalTokens == 9_999)
    }

    @Test func sessionPathResolverHonorsCodexHomeAndExplicitSessions() throws {
        let root = try TempFolder()
        let home = root.url.appendingPathComponent("home").path
        let codexHome = root.url.appendingPathComponent("custom-codex").path
        #expect(SessionPathResolver.resolveSessions(arguments: ["app"], environment: ["CODEX_HOME": codexHome], homeDirectory: home)
                == URL(fileURLWithPath: codexHome).appendingPathComponent("sessions").path)
        let explicit = root.url.appendingPathComponent("explicit-sessions").path
        #expect(SessionPathResolver.resolveSessions(arguments: ["app", "--sessions", explicit], environment: [:], homeDirectory: home)
                == explicit)
    }

    @Test func rejectsNonDesktopRootSession() throws {
        let root = try TempFolder()
        let url = root.url.appendingPathComponent("rollout-2026-07-18T00-00-00-99999999-8888-7777-6666-555555555555.jsonl")
        try [#"{"type":"session_meta","payload":{"originator":"Codex CLI","source":"exec"}}"#,
             Self.tokenEvent(totalTokens: 100)].joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        #expect(TokenLogMonitor(sessionRoot: root.path).poll(forceFullScan: true) == nil)
    }

    @Test func acceptsSessionMetadataLongerThan64KiB() throws {
        let root = try TempFolder()
        let directory = root.url.appendingPathComponent("sessions/2026/07/18", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("rollout-2026-07-18T00-00-00-12345678-1234-5678-9012-123456789012.jsonl")
        let metadata: [String: Any] = ["type": "session_meta",
                                       "payload": ["padding": String(repeating: "x", count: 80 * 1024),
                                                   "originator": "Codex Desktop", "source": "vscode"]]
        var data = try JSONSerialization.data(withJSONObject: metadata)
        data.append(0x0A)
        data.append(Data(Self.tokenEvent(totalTokens: 88_000).utf8))
        try data.write(to: url)
        #expect(TokenLogMonitor(sessionRoot: root.path).poll(forceFullScan: true)?.totalTokens == 88_000)
    }

    @Test func damagedTailKeepsPreviousCompleteTokenSnapshot() throws {
        let root = try TempFolder()
        let url = try Self.makeSession(root, threadID: "11111111-2222-3333-4444-555555555555", totalTokens: 12_345)
        try append(url.path, "\n{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":")
        #expect(TokenLogMonitor(sessionRoot: root.path).poll(forceFullScan: true)?.totalTokens == 12_345)
    }

    @Test func derivedMetricsAreClamped() {
        let snapshot = TokenSnapshot(threadID: "thread", logPath: "/tmp/log.jsonl", totalTokens: 10, inputTokens: 5,
                                     cachedInputTokens: 9, outputTokens: 1, reasoningOutputTokens: 0,
                                     contextUsedTokens: 200, contextWindowTokens: 100, updatedAt: Date())
        #expect(snapshot.uncachedInputTokens == 0 && snapshot.contextPercent == 100)
    }

    // MARK: Windows TurnChecks.cs

    static func rootMeta(_ id: String, originator: String = "Codex Desktop", source: String = "vscode") -> String {
        #"{"type":"session_meta","payload":{"id":"\#(id)","originator":"\#(originator)","source":"\#(source)"}}"#
    }

    static func counted(_ total: Int64) -> String {
        #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total),"input_tokens":\#(total),"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0},"last_token_usage":{"total_tokens":\#(total)},"model_context_window":1000}}}"#
    }

    @Test func continuationFilesAndGrowth() throws {
        let sessions = try TempFolder()
        let threadA = "01a0b8a7-0000-7000-8000-00000000000a", otherID = "01a0b9c4-0000-7000-8000-00000000000b"
        let firstFile = sessions.file("rollout-2026-09-19T16-53-03-\(threadA).jsonl")
        let secondFile = sessions.file("rollout-2026-09-19T22-04-09-\(threadA)_\(otherID).jsonl")
        try write(firstFile, Self.rootMeta(threadA) + "\n" + Self.counted(111) + "\n")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-20 * 86_400)], ofItemAtPath: firstFile)
        let continued = TokenLogMonitor(sessionRoot: sessions.path)
        continued.preferredThreadID = threadA
        let one = continued.poll()
        #expect(one?.totalTokens == 111 && one?.threadID == threadA, "a chat with one log file reads that file")
        try write(secondFile, Self.rootMeta(threadA) + "\n" + Self.counted(222) + "\n")
        var after: TokenSnapshot?
        for _ in 0..<40 where after?.totalTokens != 222 {
            Thread.sleep(forTimeInterval: 0.05)
            after = continued.poll()
        }
        #expect(after?.totalTokens == 222 && after?.threadID == threadA
                && (after?.logPath as NSString?)?.lastPathComponent == (secondFile as NSString).lastPathComponent,
                "when the chat is continued in a second file, that newer file is read and still counts as the same chat")
        let restarted = TokenLogMonitor(sessionRoot: sessions.path)
        restarted.preferredThreadID = threadA
        #expect(restarted.poll()?.totalTokens == 222, "after a restart the newest file of the chat is chosen")

        let threadF = "01a0b8a7-0000-7000-8000-00000000000f"
        let frozenFile = sessions.file("rollout-2026-09-19T22-30-00-\(threadF).jsonl")
        try write(frozenFile, Self.rootMeta(threadF) + "\n" + Self.counted(500) + "\n")
        let frozenAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 5)
        try FileManager.default.setAttributes([.modificationDate: frozenAt], ofItemAtPath: frozenFile)
        let frozen = TokenLogMonitor(sessionRoot: sessions.path)
        frozen.preferredThreadID = threadF
        #expect(frozen.poll()?.contextUsedTokens == 500, "an open chat's log is read")
        try append(frozenFile, Self.counted(940) + "\n")
        try FileManager.default.setAttributes([.modificationDate: frozenAt], ofItemAtPath: frozenFile)
        #expect(frozen.poll()?.contextUsedTokens == 940, "a log that grew is read again although its write time stayed the same")

        let threadC = "01a0b8a7-0000-7000-8000-00000000000c"
        try write(sessions.file("rollout-2026-09-19T23-00-00-\(threadC).jsonl"),
                  #"{"type":"session_meta","payload":{"id":"\#(threadC)","originator":"codex_cli_rs","source":"cli","cli_version":"0.1.0","instructions":"secret words"}}"#
                  + "\n" + Self.counted(333) + "\n")
        let described = TokenLogMonitor(sessionRoot: sessions.path)
        let report = described.describe(threadID: threadC)
        #expect(report.contains("log files 1") && report.contains("app codex_cli_rs") && report.contains("source cli")
                && report.contains("used no") && report.contains("token count found") && !report.contains("secret"),
                "the bug report says why a chat's log is not used, without its content")
        #expect(described.describe(threadID: threadA).contains("log files 2") && described.describe(threadID: nil).contains("chat: none"))

        let threadW = "01a0b8a7-0000-7000-8000-00000000000d"
        try write(sessions.file("rollout-2026-09-19T23-10-00-\(threadW).jsonl"),
                  Self.rootMeta(threadW, originator: "codex_work_desktop") + "\n" + Self.counted(444) + "\n")
        let work = TokenLogMonitor(sessionRoot: sessions.path)
        work.preferredThreadID = threadW
        let worked = work.poll()
        #expect(worked?.totalTokens == 444 && worked?.threadID == threadW, "a desktop build named codex_work_desktop is read too")
        let cli = TokenLogMonitor(sessionRoot: sessions.path)
        cli.preferredThreadID = threadC
        #expect(cli.poll() == nil, "a CLI chat is not a desktop chat")
        let any = TokenLogMonitor(sessionRoot: sessions.path)
        any.anyApp = true
        any.preferredThreadID = threadC
        #expect(any.poll()?.totalTokens == 333, "anyApp reads CLI/Paseo sessions regardless of originator or source")
    }

    @Test func anyAppAcceptsCliAndSubagentSourcesWhileDesktopModeRejectsThem() throws {
        let sessions = try TempFolder()
        let cliThread = "01a0b8a7-0000-7000-8000-0000000000c1"
        let subagentThread = "01a0b8a7-0000-7000-8000-0000000000c2"
        let desktopSubagentThread = "01a0b8a7-0000-7000-8000-0000000000c3"

        try write(sessions.file("rollout-2026-09-19T23-20-00-\(cliThread).jsonl"),
                  #"{"type":"session_meta","payload":{"id":"\#(cliThread)","originator":"codex_cli_rs","source":"cli"}}"#
                  + "\n" + Self.counted(510) + "\n")
        try write(sessions.file("rollout-2026-09-19T23-21-00-\(subagentThread).jsonl"),
                  #"{"type":"session_meta","payload":{"id":"\#(subagentThread)","originator":"paseo","source":{"subagent":{"id":"x"}}}}"#
                  + "\n" + Self.counted(620) + "\n")
        try write(sessions.file("rollout-2026-09-19T23-22-00-\(desktopSubagentThread).jsonl"),
                  #"{"type":"session_meta","payload":{"id":"\#(desktopSubagentThread)","originator":"Codex Desktop","source":{"subagent":{"id":"x"}}}}"#
                  + "\n" + Self.counted(730) + "\n")

        // Desktop-only mode (anyApp == false) rejects CLI and subagent sources (even with desktop originator).
        let desktop = TokenLogMonitor(sessionRoot: sessions.path)
        for id in [cliThread, subagentThread, desktopSubagentThread] {
            desktop.preferredThreadID = id
            #expect(desktop.poll(forceFullScan: true) == nil)
        }

        // anyApp == true (Paseo Codex mode) accepts both source "cli" and object-typed {"subagent": {"id": "x"}}.
        let any = TokenLogMonitor(sessionRoot: sessions.path)
        any.anyApp = true
        any.preferredThreadID = cliThread
        #expect(any.poll(forceFullScan: true)?.totalTokens == 510)
        any.preferredThreadID = subagentThread
        #expect(any.poll(forceFullScan: true)?.totalTokens == 620)
        any.preferredThreadID = desktopSubagentThread
        #expect(any.poll(forceFullScan: true)?.totalTokens == 730)
    }

    @Test func symlinkedSessionRootIsEnumerated() throws {
        let backing = try TempFolder()
        let linkParent = try TempFolder()
        let threadID = "22222222-3333-4444-5555-666666666666"
        try Self.makeSession(backing, threadID: threadID, totalTokens: 54_321)
        let realSessions = backing.url.appendingPathComponent("sessions", isDirectory: true)
        let symlinkSessions = linkParent.url.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkSessions, withDestinationURL: realSessions)
        let snapshot = TokenLogMonitor(sessionRoot: symlinkSessions.path).poll(forceFullScan: true)
        #expect(snapshot?.threadID == threadID && snapshot?.totalTokens == 54_321)
    }
}
