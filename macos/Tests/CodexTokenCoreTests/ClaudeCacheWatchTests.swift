import Foundation
import Testing
@testable import CodexTokenCore

// Ports of the Windows ClaudeChecks.cs cache-watch, cache-window, plugin-switch and turn-end checks
// (src/TokenOverlay/ClaudeChecks.cs :679–:1178, spec docs/port-spec/cache.md §6). Same inputs as there; only temp
// folders are written, no Claude Code is run.

private func json(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
}

private func scratch(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cache-watch-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func folder(_ parent: URL, _ name: String) throws -> URL {
    let url = parent.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writeLines(_ url: URL, _ lines: [String]) throws {
    try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: false, encoding: .utf8)
}

private func appendLines(_ url: URL, _ lines: [String]) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
}

private func setModified(_ url: URL, _ date: Date) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
}

/// Now in whole seconds, so log timestamps (milliseconds) give exact minutes, as .NET's 7-digit "o" times do.
private func wholeNow() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }

private func newID() -> String { UUID().uuidString.lowercased() }

private func iso(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: date)
}

/// The log lines of ClaudeChecks' cache-watch block, at `wallNow` minus minutes.
private struct Logs {
    let wallNow: Date
    func line(_ id: String, _ minutesAgo: Double, _ read: Int64, subtype: String? = nil) -> String {
        let timestamp = iso(wallNow.addingTimeInterval(-minutesAgo * 60))
        if let subtype { return json(["type": "system", "subtype": subtype, "uuid": id, "timestamp": timestamp]) }
        return json(["type": "assistant", "uuid": id, "cwd": "/work/big-project", "timestamp": timestamp,
                     "message": ["id": id, "stop_reason": "end_turn",
                                 "usage": ["input_tokens": 10, "cache_creation_input_tokens": 1_000, "cache_read_input_tokens": read,
                                           "output_tokens": 5,
                                           "cache_creation": ["ephemeral_1h_input_tokens": 1_000, "ephemeral_5m_input_tokens": 0]]]])
    }
    func prompt(_ id: String, _ minutesAgo: Double) -> String {
        json(["type": "user", "uuid": id, "promptId": id, "timestamp": iso(wallNow.addingTimeInterval(-minutesAgo * 60)),
              "message": ["role": "user", "content": "x"]])
    }
    func ms(_ minutesAgo: Double) -> Int64 { Int64(((wallNow.timeIntervalSince1970 - minutesAgo * 60) * 1000).rounded()) }
    func date(_ minutesAgo: Double) -> Date { Date(timeIntervalSince1970: Double(ms(minutesAgo)) / 1000) }
}

private func bridge(aliveAt: Date, lastAt: Date? = nil, code: Int = ClaudeCacheWatch.modCode) -> ClaudeCacheBridge {
    var b = ClaudeCacheBridge(aliveAt: aliveAt, lastAt: lastAt, handled: "", pingAt: nil, pingOK: false, pingReason: nil,
                              pingRead: 0, pingWrite: 0, compactedAt: nil)
    b.code = code
    return b
}

private func report(_ folder: URL, _ id: String, _ object: [String: Any]) throws {
    try json(object).write(to: folder.appendingPathComponent(id + ".json"), atomically: false, encoding: .utf8)
}

private func clock(_ date: Date) -> String { ClaudeCachePings.clock(date) }

// MARK: - lapse watch

@Suite struct ClaudeCacheWatchChecks {
    @Test func dueTenMinutesBeforeTheLapse() {
        let lastAt = Date(timeIntervalSince1970: 1_791_158_462) // 2026-10-05T00:01:02Z
        let state = ClaudeCacheState(sessionInput: 201_020, sessionCached: 100_000, lastRequest: lastAt, ttlMinutes: 60, lastContext: 101_010)
        var large = state; large.lastContext = 200_000
        var compacted = large; compacted.compacted = true
        var fiveMinutes = large; fiveMinutes.ttlMinutes = 5
        #expect(ClaudeCacheWatch.due(large, now: lastAt.addingTimeInterval(51 * 60)).map { abs($0 - 9) < 1e-9 } == true)
        #expect(ClaudeCacheWatch.due(large, now: lastAt.addingTimeInterval(49 * 60)) == nil)
        #expect(ClaudeCacheWatch.due(large, now: lastAt.addingTimeInterval(61 * 60)) == nil)
        #expect(ClaudeCacheWatch.due(state, now: lastAt.addingTimeInterval(51 * 60)) == nil)
        #expect(ClaudeCacheWatch.due(compacted, now: lastAt.addingTimeInterval(51 * 60)) == nil)
        #expect(ClaudeCacheWatch.due(fiveMinutes, now: lastAt.addingTimeInterval(60)) == nil,
                "due 10 minutes before the lapse, not for a small, compacted or 5-minute cache, not once lapsed")
    }

    @Test func acrossAllLogsOnlyTheLargeOneToldOnce() throws {
        let root = try scratch("watch")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try folder(root, "-work-big")
        let logs = Logs(wallNow: wholeNow())
        let big = newID()
        let bigLog = project.appendingPathComponent(big + ".jsonl")
        try writeLines(bigLog, [logs.prompt("u1", 53), logs.line("a1", 52, 300_000)])
        try writeLines(project.appendingPathComponent(newID() + ".jsonl"),
                       [logs.prompt("u2", 53), logs.line("a2", 52, 300_000), logs.line("b2", 51, 0, subtype: "compact_boundary")])
        try writeLines(project.appendingPathComponent(newID() + ".jsonl"), [logs.prompt("u3", 53), logs.line("a3", 52, 50_000)])
        try writeLines(project.appendingPathComponent(newID() + ".jsonl"), [logs.prompt("u4", 23), logs.line("a4", 22, 300_000)])
        let noBridge = root.appendingPathComponent("no-bridge")
        let watch = ClaudeCacheWatch()
        let first = watch.check(now: logs.wallNow, root: root, titleOf: { $0 == big ? "토큰 오버레이 캐시 알림 만들기 아주 긴 세션 제목" : nil },
                                bridgeFolder: noBridge)
        let second = watch.check(now: logs.wallNow.addingTimeInterval(60), root: root, titleOf: { _ in nil }, bridgeFolder: noBridge)
        let untitled = ClaudeCacheWatch().check(now: logs.wallNow, root: root, titleOf: { _ in nil }, bridgeFolder: noBridge)
        try appendLines(bigLog, [logs.prompt("u5", 0.5), logs.line("a5", 0.4, 301_000)])
        let afterNew = watch.check(now: logs.wallNow.addingTimeInterval(51 * 60), root: root, titleOf: { _ in nil }, bridgeFolder: noBridge)
        #expect(first.count == 1 && first.first?.name == "토큰 오버레이 캐시 알림 만들기 아주 긴 …" && first.first?.context == 301_010
                && abs((first.first?.minutesLeft ?? 0) - 8) < 0.1)
        #expect(second.isEmpty, "told once until the next request")
        #expect(afterNew.map(\.name) == ["big-project"] && afterNew.first?.context == 302_010)
        #expect(untitled.map(\.name) == ["big-project"], "the app's title, else the folder name")
        #expect(ClaudeCacheWatch.notice(first).text
                == "토큰 오버레이 캐시 알림 만들기 아주 긴 … · 8분 뒤 301.0k 다시 저장\n자리를 비울 거면 그 세션에서 /compact")
        #expect(ClaudeCacheWatch.notice(first).title == "Claude 캐시 곧 만료 · 압축 안 한 세션")
        let many = (1...5).map { ClaudeCacheWatch.Warning(name: "s\($0)", minutesLeft: Double(10 - $0), context: 300_000) }
        #expect(ClaudeCacheWatch.notice(many).text.hasPrefix("s5 · 5분 뒤") && ClaudeCacheWatch.notice(many).text.contains("\n그 밖에 2개\n"),
                "three lines at most, soonest first, then how many more")
    }

    @Test func linkedProjectFolderListedOnce() throws {
        let root = try scratch("linked")
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = Logs(wallNow: wholeNow())
        let real = try folder(root, "Z-real")
        try writeLines(real.appendingPathComponent(newID() + ".jsonl"), [logs.prompt("j1", 23), logs.line("k1", 22, 300_000)])
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("A-link"), withDestinationURL: real)
        let watch = ClaudeCacheWatch()
        watch.check(now: logs.wallNow, root: root, titleOf: { _ in nil }, bridgeFolder: root.appendingPathComponent("no-bridge"))
        #expect(watch.sessions.count == 1, "a session seen through a linked project folder is listed once")
    }

    @Test func projectFoldersOrdersRealBeforeSymlinksAndCheckPreservesBridge() throws {
        let root = try scratch("proj-order")
        defer { try? FileManager.default.removeItem(at: root) }
        let external = try scratch("proj-ext")
        defer { try? FileManager.default.removeItem(at: external) }

        let realB = try folder(root, "b-real")
        let realZ = try folder(root, "z-real")
        let extA = try folder(external, "target-a")
        let extC = try folder(external, "target-c")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a-link"), withDestinationURL: extA)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("c-link"), withDestinationURL: extC)
        // Regular file and broken symlink must be ignored by projectFolders.
        try "ignore".write(to: root.appendingPathComponent("0-file.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("0-broken").path,
                                                   withDestinationPath: "/nonexistent/claude-cache-watch-target")

        let ordered = ClaudeCacheWatch.projectFolders(root)
        #expect(ordered == [realB.path, realZ.path, root.path + "/a-link", root.path + "/c-link"],
                "real folders must precede symlinked folders, each sorted alphabetically")

        // Verify check() picks up an old log kept alive by a bridge file and skips non-.jsonl files.
        let logs = Logs(wallNow: wholeNow())
        let sid = newID()
        let oldLog = realB.appendingPathComponent(sid + ".jsonl")
        try writeLines(oldLog, [logs.prompt("p1", 80), logs.line("a1", 75, 250_000)])
        try FileManager.default.setAttributes([.modificationDate: logs.wallNow.addingTimeInterval(-75 * 60)], ofItemAtPath: oldLog.path)
        try "noise".write(to: realB.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let bridgeDir = try folder(root, "_bridge")
        let recentPingMs = Int64(logs.wallNow.addingTimeInterval(-10 * 60).timeIntervalSince1970 * 1000)
        try Data(#"{"v":1,"code":14,"sessionId":"\#(sid)","lastAt":\#(recentPingMs),"context":250000,"ttl":60,"compacted":false,"busy":false}"#.utf8)
            .write(to: bridgeDir.appendingPathComponent(sid + ".json"))

        let watch = ClaudeCacheWatch()
        watch.check(now: logs.wallNow, root: root, titleOf: { $0 == sid ? "브리지 세션" : nil }, bridgeFolder: bridgeDir)
        #expect(watch.sessions.count == 1 && watch.sessions[0].id == sid && watch.sessions[0].name == "브리지 세션")
    }

    @Test func modifiedAndCheckUseLstatMtimeForSymlinkedSessionLogs() throws {
        let root = try scratch("sym-lstat")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try folder(root, "proj")
        let external = try scratch("sym-lstat-ext")
        defer { try? FileManager.default.removeItem(at: external) }

        let logs = Logs(wallNow: wholeNow())
        let sid = newID()
        let targetFile = external.appendingPathComponent(sid + ".jsonl")
        try writeLines(targetFile, [logs.prompt("p1", 25), logs.line("a1", 20, 260_000)])
        // Set the target file's mtime far in the past (> 65 min old), while creating a fresh symlink now.
        let oldTargetDate = logs.wallNow.addingTimeInterval(-3 * 3600)
        try FileManager.default.setAttributes([.modificationDate: oldTargetDate], ofItemAtPath: targetFile.path)

        let linkFile = project.appendingPathComponent(sid + ".jsonl")
        try FileManager.default.createSymbolicLink(at: linkFile, withDestinationURL: targetFile)

        let fmLstatDate = try #require((try FileManager.default.attributesOfItem(atPath: linkFile.path))[.modificationDate] as? Date)
        let watchModified = try #require(ClaudeCacheWatch.modified(linkFile.path))
        #expect(abs(watchModified.timeIntervalSince(fmLstatDate)) < 0.001,
                "ClaudeCacheWatch.modified must match FileManager.attributesOfItem (lstat) mtime on symlinks")
        #expect(abs(watchModified.timeIntervalSince(oldTargetDate)) > 60,
                "lstat mtime of fresh symlink must reflect symlink itself rather than stale target mtime")

        // check() must treat the fresh symlink as fresh via AT_SYMLINK_NOFOLLOW without needing a bridge file.
        let watch = ClaudeCacheWatch()
        watch.check(now: logs.wallNow, root: root, titleOf: { $0 == sid ? "심볼릭 세션" : nil }, bridgeFolder: root.appendingPathComponent("no-bridge"))
        #expect(watch.sessions.count == 1 && watch.sessions[0].id == sid && watch.sessions[0].name == "심볼릭 세션")
    }

    @Test func rootOrEmptyCwdFallsBackToShortSessionID() throws {
        let root = try scratch("root-cwd")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try folder(root, "-root")
        let logs = Logs(wallNow: wholeNow())
        func assistantWithCwd(_ id: String, _ cwd: String) -> String {
            json(["type": "assistant", "uuid": id, "cwd": cwd, "timestamp": iso(logs.wallNow.addingTimeInterval(-20 * 60)),
                  "message": ["id": id, "stop_reason": "end_turn",
                              "usage": ["input_tokens": 10, "cache_creation_input_tokens": 1_000, "cache_read_input_tokens": 300_000,
                                        "output_tokens": 5,
                                        "cache_creation": ["ephemeral_1h_input_tokens": 1_000, "ephemeral_5m_input_tokens": 0]]]])
        }
        let rootID = newID(), emptyID = newID()
        try writeLines(project.appendingPathComponent(rootID + ".jsonl"), [logs.prompt("u1", 21), assistantWithCwd("a1", "/")])
        try writeLines(project.appendingPathComponent(emptyID + ".jsonl"), [logs.prompt("u2", 21), assistantWithCwd("a2", "")])
        let watch = ClaudeCacheWatch()
        watch.check(now: logs.wallNow, root: root, titleOf: { _ in nil }, bridgeFolder: root.appendingPathComponent("no-bridge"))
        let byID = Dictionary(uniqueKeysWithValues: watch.sessions.map { ($0.id, $0.name) })
        #expect(byID[rootID] == String(rootID.prefix(8)))
        #expect(byID[emptyID] == String(emptyID.prefix(8)))
    }

    @Test func pluginPingAndReportedCompaction() throws {
        let root = try scratch("mod")
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = Logs(wallNow: wholeNow())
        let bridgeFolder = try folder(root, "bridge")
        let projects = try folder(root, "projects")
        let big = newID()
        try writeLines(try folder(projects, "-work-big").appendingPathComponent(big + ".jsonl"),
                       [logs.prompt("u1", 53), logs.line("a1", 52, 300_000)])
        let other = try folder(projects, "-work-mod")
        let pinged = newID()
        let pingedLog = other.appendingPathComponent(pinged + ".jsonl")
        try writeLines(pingedLog, [logs.prompt("m1", 80), logs.line("n1", 79, 300_000)])
        try setModified(pingedLog, logs.wallNow.addingTimeInterval(-79 * 60))
        try report(bridgeFolder, pinged, ["v": 1, "sessionId": pinged, "aliveAt": logs.ms(0.2), "busy": false, "lastAt": logs.ms(30),
                                          "context": 301_010, "compacted": false, "handled": "r1",
                                          "ping": ["request": "r1", "at": logs.ms(30), "ok": true, "read": 300_000, "write": 0]])
        let folded = newID()
        try writeLines(other.appendingPathComponent(folded + ".jsonl"), [logs.prompt("m2", 53), logs.line("n2", 52, 300_000)])
        try report(bridgeFolder, folded, ["v": 1, "sessionId": folded, "aliveAt": logs.ms(5), "lastAt": logs.ms(52), "context": 0,
                                          "compacted": true, "handled": "", "compactedAt": logs.ms(1)])
        let watch = ClaudeCacheWatch()
        let early = watch.check(now: logs.wallNow, root: projects, titleOf: { _ in nil }, bridgeFolder: bridgeFolder)
        let listed = watch.sessions
        let late = watch.check(now: logs.wallNow.addingTimeInterval(21 * 60), root: projects, titleOf: { _ in nil }, bridgeFolder: bridgeFolder)
        let p = try #require(listed.first { $0.id == pinged })
        #expect(p.partner && abs(p.lapsesAt.timeIntervalSince(logs.wallNow) / 60 - 30) < 0.1 && p.bridge?.pingOK == true
                && p.bridge?.pingRead == 300_000)
        #expect(listed.first { $0.id == folded }?.compaction == ClaudeCacheWatch.Compaction.none,
                "a compaction the plugin only reports does not end the count")
        let b = try #require(listed.first { $0.id == big })
        #expect(!b.partner && b.bridge == nil)
        #expect(!early.contains { $0.id == pinged } && late.contains { $0.id == pinged && !$0.partner })
        #expect(ClaudeCacheWatch.notice([.init(name: "a", minutesLeft: 8, context: 300_000, id: pinged, partner: true)]).text
            .hasSuffix("\n눌러서 핑할 세션 고르기 · 그냥 두면 만료 5분 전 자동 압축"), "the notice says a click pings")
        #expect(listed.map(\.lapsesAt) == listed.map(\.lapsesAt).sorted(), "soonest lapse first")

        let request = try ClaudeCacheWatch.requestPing(sessionID: pinged, bridgeFolder: bridgeFolder)
        #expect(try String(contentsOf: bridgeFolder.appendingPathComponent(pinged + ".ping"), encoding: .utf8) == request
                && request.count == 32 && request.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(throws: (any Error).self) { try ClaudeCacheWatch.requestPing(sessionID: "../x", bridgeFolder: bridgeFolder) }
    }

    @Test func pluginRunningOnlyWhileSomeReportIsFresh() throws {
        let quiet = try scratch("quiet-bridge")
        defer { try? FileManager.default.removeItem(at: quiet) }
        let none = ClaudeCacheWatch.partnerRunning(now: Date(), bridgeFolder: quiet)
            || ClaudeCacheWatch.partnerRunning(now: Date(), bridgeFolder: quiet.appendingPathComponent("missing"))
        try "{}".write(to: quiet.appendingPathComponent("old.json"), atomically: false, encoding: .utf8)
        try setModified(quiet.appendingPathComponent("old.json"), Date().addingTimeInterval(-300))
        let staleOnly = ClaudeCacheWatch.partnerRunning(now: Date(), bridgeFolder: quiet)
        try "{}".write(to: quiet.appendingPathComponent("new.json"), atomically: false, encoding: .utf8)
        #expect(!none && !staleOnly && ClaudeCacheWatch.partnerRunning(now: Date(), bridgeFolder: quiet),
                "the plugin counts as running only while some session's report is fresh (else the Ctrl list keeps the turns)")
    }
}

// MARK: - plugin switch

@Suite struct ClaudeModSetupChecks {
    @Test func stateFromClaudeSettings() throws {
        let root = try scratch("mod-settings")
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = root.appendingPathComponent("settings.json").path
        let ours = root.appendingPathComponent("data/claude-mod").path
        func registered(_ path: String, _ enabled: Bool) throws {
            try json(["extraKnownMarketplaces": ["tokenoverlay": ["source": ["source": "directory", "path": path]]],
                      "enabledPlugins": [ClaudeModSetup.plugin: enabled]]).write(toFile: settings, atomically: false, encoding: .utf8)
        }
        let missing = ClaudeModSetup.read(settingsPath: settings, folder: ours)
        try registered(ours + "/", true)
        let mine = ClaudeModSetup.read(settingsPath: settings, folder: ours)
        try registered(ours.uppercased(), true)
        let otherCase = ClaudeModSetup.read(settingsPath: settings, folder: ours)
        try registered("/Users/dev/claude-mod", true)
        let elsewhere = ClaudeModSetup.read(settingsPath: settings, folder: ours)
        try registered(ours, false)
        let disabled = ClaudeModSetup.read(settingsPath: settings, folder: ours)
        try "{ not json".write(toFile: settings, atomically: false, encoding: .utf8)
        let unreadable = ClaudeModSetup.read(settingsPath: settings, folder: ours)
        try "{ // comment\n \"enabledPlugins\": {\"tokenoverlay-cache@tokenoverlay\": true,}, \"extraKnownMarketplaces\": {\"tokenoverlay\": {\"source\": {\"path\": \"\(ours)\"}}} }"
            .write(toFile: settings, atomically: false, encoding: .utf8)
        let commented = ClaudeModSetup.read(settingsPath: settings, folder: ours)
        #expect(missing == .off && mine == .on && otherCase == .on && elsewhere == .otherFolder && disabled == .off && unreadable == .off
                && commented == .on, "on only when this overlay's folder is registered and the plugin enabled; another folder told apart")
        #expect(ClaudeModSetup.status(cli: nil, settingsPath: settings, folder: ours) == .noClaudeCode)
    }

    @Test func stepsOnAndOff() throws {
        let root = try scratch("mod-steps")
        defer { try? FileManager.default.removeItem(at: root) }
        let ours = root.appendingPathComponent("claude-mod").path
        #expect(ClaudeModSetup.steps(enabled: true, folder: ours).map { $0.joined(separator: " ") }
                == ["plugin marketplace add \(ours)", "plugin install tokenoverlay-cache@tokenoverlay"])
        #expect(ClaudeModSetup.steps(enabled: false, folder: ours).map { $0.joined(separator: " ") }
                == ["plugin uninstall tokenoverlay-cache@tokenoverlay", "plugin marketplace remove tokenoverlay"])
        var ran: [[String]] = []
        #expect(ClaudeModSetup.set(enabled: true, cli: "unused", folder: root.appendingPathComponent("no-mod").path,
                                   run: { _, step, _ in ran.append(step); return (0, "") }) == ClaudeModSetup.missingFiles && ran.isEmpty,
                "nothing runs without the plugin's files")
        try FileManager.default.createDirectory(atPath: ours + "/.claude-plugin", withIntermediateDirectories: true)
        try "{}".write(toFile: ours + "/.claude-plugin/marketplace.json", atomically: false, encoding: .utf8)
        let on = ClaudeModSetup.set(enabled: true, cli: "claude", folder: ours, run: { cli, step, timeout in
            ran.append([cli] + step + ["\(Int(timeout))"]); return (0, "✔ Successfully") })
        #expect(on == nil && ran == [["claude", "plugin", "marketplace", "add", ours, "60"],
                                     ["claude", "plugin", "install", "tokenoverlay-cache@tokenoverlay", "60"]])
        ran = []
        let offGone = ClaudeModSetup.set(enabled: false, cli: "claude", folder: ours, run: { _, step, _ in
            ran.append(step); return (1, "✘ Plugin \"tokenoverlay-cache\" not found") })
        #expect(offGone == nil && ran.count == 2, "switching off what is already gone is the state wanted")
        let failed = ClaudeModSetup.set(enabled: true, cli: "claude", folder: ours, run: { _, _, _ in (1, "✘ Failed to add") })
        let silent = ClaudeModSetup.set(enabled: true, cli: "claude", folder: ours, run: { _, _, _ in (2, "") })
        #expect(failed == "✘ Failed to add" && silent == "Claude Code가 2(으)로 끝남")
        #expect(ClaudeModSetup.lastLine("a\n\n  ✔ Done  \n\n") == "✔ Done")

        // Uninstall removes only our own registration, never another folder's or when already off.
        let settings = root.appendingPathComponent("settings.json").path
        let escapedOurs = ours.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        try #"{"extraKnownMarketplaces":{"tokenoverlay":{"source":{"source":"directory","path":"\#(escapedOurs)"}}},"enabledPlugins":{"tokenoverlay-cache@tokenoverlay":true}}"#
            .write(toFile: settings, atomically: false, encoding: .utf8)
        ran = []
        let okUninstall = ClaudeModSetup.uninstall(cli: "claude", settingsPath: settings, folder: ours, run: { _, step, _ in ran.append(step); return (0, "") })
        #expect(okUninstall == nil && ran.count == 2, "uninstall runs both off steps when our folder is registered")
        let failUninstall = ClaudeModSetup.uninstall(cli: "claude", settingsPath: settings, folder: ours, run: { _, _, _ in (1, "✘ CLI error") })
        #expect(failUninstall == "✘ CLI error", "uninstall returns the failure text so the caller can report it")
        ran = []
        let otherUninstall = ClaudeModSetup.uninstall(cli: "claude", settingsPath: settings, folder: root.appendingPathComponent("other").path,
                                                      run: { _, step, _ in ran.append(step); return (0, "") })
        #expect(otherUninstall == nil && ran.isEmpty, "uninstall leaves another folder's registration untouched")

        // Folder identity: a symlink to the same directory counts as the same folder.
        let link = root.appendingPathComponent("mod-link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: ours)
        #expect(ClaudeModSetup.sameFolder(ours, link))
    }

    @Test func runsAProgramAndTakesItsLastLine() {
        let result = ClaudeModSetup.runCLI("/bin/sh", ["-c", "echo first; echo '  last  '; echo err >&2; exit 3"], 10)
        #expect(result.code == 3 && result.output == "err")
        let slow = ClaudeModSetup.runCLI("/bin/sleep", ["5"], 0.3)
        #expect(slow.code == -1 && slow.output == "Claude Code가 응답하지 않음")
    }

    @Test func runCLITimeoutFallsBackToSIGKILLWhenTermIgnored() throws {
        let dir = try scratch("sigkill")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("child.pid")
        let script = "trap '' TERM; echo $$ > '\(pidFile.path)'; exec /bin/sleep 30"
        let result = ClaudeModSetup.runCLI("/bin/sh", ["-c", script], 0.2)
        #expect(result.code == -1 && result.output == "Claude Code가 응답하지 않음")
        let pidText = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(pid_t(pidText))
        #expect(kill(pid, 0) != 0, "process ignoring SIGTERM must be terminated with SIGKILL")
    }

    @Test func runCLIReturnsPromptlyWhenChildHoldsStdoutOpen() throws {
        let dir = try scratch("child-pipe")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("grandchild.pid")
        defer {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let pid = pid_t(text), pid > 0 {
                _ = kill(pid, SIGKILL)
            }
        }
        let script = "echo '✔ Done'; (/bin/sleep 30 & echo $! > '\(pidFile.path)'); exit 0"
        let started = Date()
        let result = ClaudeModSetup.runCLI("/bin/sh", ["-c", script], 10)
        let elapsed = Date().timeIntervalSince(started)
        #expect(result.code == 0 && result.output == "✔ Done")
        #expect(elapsed < 2.5, "runCLI must return promptly even when a background child keeps stdout/stderr open (took \(elapsed)s)")
    }

    @Test func desktopClaudeCodeFirstNewestBuild() throws {
        let home = try scratch("home")
        defer { try? FileManager.default.removeItem(at: home) }
        func make(_ version: String, _ build: String, _ age: TimeInterval) throws -> String {
            let folder = home.appendingPathComponent("Library/Application Support/Claude/claude-code/\(version)/\(build)/claude.app/Contents/MacOS")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let cli = folder.appendingPathComponent("claude")
            try "#!/bin/sh\n".write(to: cli, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755, .modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: cli.path)
            return cli.path
        }
        _ = try make("2.1.330", "aaa", 3600)
        let newest = try make("2.1.335", "bbb", 60)
        #expect(ClaudeModSetup.findCLI(home: home) == newest)
    }

    /// Ports of :798/:802 and :1172/:1178: the app carries the plugin it compares sessions against, and the Windows
    /// overlay was bumped with it.
    @Test func thePluginCarriedIsTheBuildComparedAgainst() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let mod = repo.appendingPathComponent("src/claude-mod")
        for file in [".claude-plugin/marketplace.json", "tokenoverlay-cache/hooks/register.ts",
                     "tokenoverlay-cache/hooks/hooks.json", "tokenoverlay-cache/.claude-plugin/plugin.json"] {
            #expect(FileManager.default.fileExists(atPath: mod.appendingPathComponent(file).path), "\(file)")
        }
        let source = try String(contentsOf: mod.appendingPathComponent("tokenoverlay-cache/hooks/register.ts"), encoding: .utf8)
        #expect(source.contains("code: \(ClaudeCacheWatch.modCode),"))
        let windows = try String(contentsOf: repo.appendingPathComponent("src/TokenOverlay/CacheWatch.cs"), encoding: .utf8)
        #expect(windows.contains("internal const int ModCode = \(ClaudeCacheWatch.modCode);")
                && windows.contains("internal const int ReloadHintCode = \(ClaudeCacheWatch.reloadHintCode);"))
        // The plugin finds the Mac bridge folder where the overlay reads it.
        #expect(source.contains("`${home}/Library/Application Support/TokenOverlay/cache-bridge`")
                && ClaudeCacheBridge.defaultFolder.path.hasSuffix("/Library/Application Support/TokenOverlay/cache-bridge"))
        #expect(source.contains("['/bin/sh', '-c', 'echo $PPID']") && !source.contains("}\\\\${sessionId}"))
        #expect(source.contains("async function staleTurnEnd(") && source.contains("turnEnd && (await staleTurnEnd($, compactAsk))")
                && source.contains("const STALE_AFTER_MS = 2_000") && ClaudeCacheWatch.turnEndStaleAfter == 2,
                "the plugin drops a stale turn-end request itself too, with the overlay's 2-second margin")
        #expect(source.contains("function overtaken(") && source.contains("if (vetoed) {") && source.contains("return { skip:")
                && source.contains("const OWN_INSTRUCTIONS = [COMPACT_INSTRUCTIONS, ASKED_INSTRUCTIONS, TURN_END_INSTRUCTIONS]")
                && source.contains("kept.compactedAt > kept.lastAt || (kept.attempt !== undefined && kept.compactedAt > kept.attempt.at)"),
                "the plugin vetoes a compaction it asked for once another came first with nothing new since")

        // The registered copy: the plugin files only, refreshed when they differ.
        let target = try scratch("staged")
        defer { try? FileManager.default.removeItem(at: target) }
        #expect(try ClaudeModSetup.stage(from: mod, to: target))
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("tokenoverlay-cache/hooks/register.ts").path)
                && ClaudeModSetup.files(in: target) == ClaudeModSetup.files(in: mod))
        #expect(try !ClaudeModSetup.stage(from: mod, to: target), "nothing changes when the copy is current")
        try "x".write(to: target.appendingPathComponent("tokenoverlay-cache/hooks/old.ts"), atomically: false, encoding: .utf8)
        try "x".write(to: target.appendingPathComponent("tokenoverlay-cache/hooks/register.ts"), atomically: false, encoding: .utf8)
        #expect(try ClaudeModSetup.stage(from: mod, to: target)
                && !FileManager.default.fileExists(atPath: target.appendingPathComponent("tokenoverlay-cache/hooks/old.ts").path)
                && (try String(contentsOf: target.appendingPathComponent("tokenoverlay-cache/hooks/register.ts"), encoding: .utf8)) == source)
        let withTests = try scratch("with-tests")
        defer { try? FileManager.default.removeItem(at: withTests) }
        try FileManager.default.createDirectory(at: withTests.appendingPathComponent("types"), withIntermediateDirectories: true)
        for name in ["types/claude-code.d.ts", "a.test.ts", "a.ts"] {
            try "x".write(to: withTests.appendingPathComponent(name), atomically: false, encoding: .utf8)
        }
        #expect(ClaudeModSetup.files(in: withTests) == ["a.ts"], "no types, no tests, as the Windows build copies it")
    }
}

// MARK: - window rows, 유지, 압축, outcome, retry

@Suite struct ClaudeCachePingsChecks {
    let wallNow = wholeNow()
    let pinged = newID()

    func row(_ b: ClaudeCacheBridge?, _ partner: Bool, lapses: Double = 30) -> ClaudeCacheWatch.Session {
        .init(id: pinged, name: "x", lapsesAt: wallNow.addingTimeInterval(lapses * 60), context: 301_010, bridge: b, partner: partner)
    }

    @Test func rowsSayWhatThePluginWillDoOrDid() throws {
        let folder = try scratch("rows")
        defer { try? FileManager.default.removeItem(at: folder) }
        let pings = ClaudeCachePings(bridgeFolder: folder)
        let alive = bridge(aliveAt: wallNow)
        let older = bridge(aliveAt: wallNow, code: 2)
        let compactAt = clock(wallNow.addingTimeInterval(25 * 60))
        let pingAt = wallNow.addingTimeInterval(-180)
        var pingedOK = alive; pingedOK.pingAt = pingAt; pingedOK.pingOK = true
        var busy = alive; busy.pingAt = pingAt; busy.pingReason = "busy"
        #expect(pings.line(row(nil, false), now: wallNow) == .init("30분 남음 · 301K", false, "확장 없음", false))
        #expect(pings.line(row(alive, false), now: wallNow).state == "확장이 멈춰 있음")
        #expect(pings.line(row(alive, true), now: wallNow)
                == .init("30분 남음 · 301K", false, compactAt + " 자동 압축 예정", true, canKeep: true, canCompact: true))
        #expect(pings.line(row(pingedOK, true), now: wallNow).state == clock(pingAt) + " 핑함")
        #expect(pings.line(row(busy, true), now: wallNow).state.hasSuffix("핑 못 함 · 작업 중이었음"))
        let soon = pings.line(row(alive, true, lapses: 4.2), now: wallNow)
        #expect(soon.left == "5분 남음 · 301K" && soon.soon,
                "each row says what the plugin will do or did, and only a session running the plugin can be pinged")

        var atHint = alive; atHint.code = ClaudeCacheWatch.reloadHintCode
        var belowHint = alive; belowHint.code = ClaudeCacheWatch.reloadHintCode - 1
        var olderPinged = older; olderPinged.pingAt = pingAt; olderPinged.pingOK = true
        let oldLine = pings.line(row(older, true), now: wallNow)
        #expect(oldLine.state == ClaudeCachePings.updateText && oldLine.canPing)
        #expect(pings.line(row(atHint, true), now: wallNow).state != ClaudeCachePings.updateText
                && pings.line(row(belowHint, true), now: wallNow).state == ClaudeCachePings.updateText)
        #expect(pings.line(row(olderPinged, true), now: wallNow).state == clock(pingAt) + " 핑함",
                "an older plugin build is told to type /reload-plugins, unless a ping is to be told of")
        #expect(ClaudeCachePings.reason("cold") == "캐시가 이미 식었음" && ClaudeCachePings.reason("cache-missed") == "캐시를 못 읽음"
                && ClaudeCachePings.reason("nothing-to-fork") == "대화가 없음" && ClaudeCachePings.reason(nil) == "응답 오류")
    }

    @Test func keepLastsEightHours() throws {
        let folder = try scratch("keep")
        defer { try? FileManager.default.removeItem(at: folder) }
        let pings = ClaudeCachePings(bridgeFolder: folder)
        let current = bridge(aliveAt: wallNow)
        let codeZero = bridge(aliveAt: wallNow, code: 0)
        let pingAt = wallNow.addingTimeInterval(-180)
        let notYet = pings.line(row(current, true), now: wallNow)
        let oldBefore = pings.line(row(codeZero, true), now: wallNow)
        try pings.keep(pinged, on: true, now: wallNow)
        let until = try #require(ClaudeCacheWatch.keepUntil(sessionID: pinged, now: wallNow, bridgeFolder: folder))
        let nextPing = clock(wallNow.addingTimeInterval(20 * 60))
        let kept = pings.line(row(current, true), now: wallNow)
        let oldMod = pings.line(row(codeZero, true), now: wallNow)
        var auto = current; auto.pingAt = pingAt; auto.pingOK = true; auto.pingAuto = true
        let autoPinged = pings.line(row(auto, true), now: wallNow)
        let keepAfter = ClaudeCacheWatch.keepUntil(sessionID: pinged, now: wallNow.addingTimeInterval(8.1 * 3600), bridgeFolder: folder)
        try pings.keep(pinged, on: false, now: wallNow)
        #expect(notYet.keep == nil && notYet.canKeep && !oldBefore.canKeep)
        #expect(abs(until.timeIntervalSince(wallNow) / 3600 - 8) < 0.01 && keepAfter == nil)
        #expect(kept.state == "\(nextPing) 자동 핑 예정 · 유지 ~\(clock(until))" && kept.canKeep && kept.keep != nil)
        #expect(oldMod.state == ClaudeCachePings.updateText && oldMod.canKeep)
        #expect(autoPinged.state == "\(clock(pingAt)) 자동 핑함 · 다음 \(nextPing) · 유지 ~\(clock(until))")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(pinged + ".keep").path)
                && ClaudeCacheWatch.keepUntil(sessionID: pinged, now: wallNow, bridgeFolder: folder) == nil,
                "유지 lasts 8 hours, says when the next automatic ping goes, and a session on an old plugin is told to reload it")
        #expect(throws: (any Error).self) { try ClaudeCacheWatch.setKeep(sessionID: "../x", on: true, now: wallNow, bridgeFolder: folder) }
    }

    @Test func compactAsksOnTheSecondPress() throws {
        let folder = try scratch("compact")
        defer { try? FileManager.default.removeItem(at: folder) }
        let compacts = ClaudeCachePings(bridgeFolder: folder)
        let alive = bridge(aliveAt: wallNow)
        let other = newID()
        let first = try compacts.compact(pinged, now: wallNow)
        let armedLine = compacts.line(row(alive, true), now: wallNow.addingTimeInterval(2))
        let lapsedArm = compacts.line(row(alive, true), now: wallNow.addingTimeInterval(6))
        let rearmed = try compacts.compact(pinged, now: wallNow.addingTimeInterval(10))
        try compacts.compact(other, now: wallNow.addingTimeInterval(11))
        let otherArmed = compacts.line(row(alive, true), now: wallNow.addingTimeInterval(11.5))
        let crossed = try compacts.compact(pinged, now: wallNow.addingTimeInterval(12))
        let askedAt = wallNow.addingTimeInterval(13)
        let asked = try compacts.compact(pinged, now: askedAt)
        let request = (try? String(contentsOf: folder.appendingPathComponent(pinged + ".compact"), encoding: .utf8)) ?? ""
        let waiting = compacts.line(row(alive, true), now: askedAt.addingTimeInterval(10))
        var answering = alive; answering.busy = true
        let whileBusy = compacts.line(row(answering, true), now: askedAt.addingTimeInterval(180))
        let silent = compacts.line(row(alive, true), now: askedAt.addingTimeInterval(180))
        var taken = alive; taken.compactHandled = request; taken.compactAt = askedAt.addingTimeInterval(20); taken.compactOK = true
        let running = compacts.line(row(taken, true), now: askedAt.addingTimeInterval(30))
        var refused = taken; refused.compactOK = false
        let failed = compacts.line(row(refused, true), now: askedAt.addingTimeInterval(30))
        let forgotten = compacts.line(row(alive, true), now: askedAt.addingTimeInterval(11 * 60))
        let compactAt = clock(wallNow.addingTimeInterval(25 * 60))
        #expect(!first && armedLine.state == ClaudeCachePings.armText && armedLine.arming && armedLine.canCompact)
        #expect(!lapsedArm.arming && lapsedArm.state != ClaudeCachePings.armText && !rearmed && !otherArmed.arming && !crossed)
        #expect(asked && request.count == 32)
        #expect(waiting.state == "압축 요청함…" && !waiting.canCompact && !waiting.arming)
        #expect(whileBusy.state == "답이 끝나면 압축" && !whileBusy.canCompact)
        #expect(silent.state == "확장이 답하지 않음" && silent.canCompact)
        #expect(running.state == "압축 중…" && !running.canCompact && failed.state == "압축 못 함" && failed.canCompact)
        #expect(forgotten.canCompact && forgotten.state == compactAt + " 자동 압축 예정")
        var code3 = alive; code3.code = 3
        let tooOld = compacts.line(row(code3, true), now: wallNow)
        #expect(!tooOld.canCompact && tooOld.state == ClaudeCachePings.updateText && !compacts.line(row(alive, false), now: wallNow).canCompact,
                "압축 asks on the second press within 5 seconds, then follows the plugin: waiting, after the reply, running, failed")
    }

    func tried(_ alive: ClaudeCacheBridge, _ minutesAgo: Double, _ by: String, _ doneAgo: Double?, _ ok: Bool,
               _ reason: String? = nil) -> ClaudeCacheBridge {
        var b = alive
        b.attempt = .init(at: wallNow.addingTimeInterval(-minutesAgo * 60), by: by,
                          done: doneAgo.map { wallNow.addingTimeInterval(-$0 * 60) }, via: "api", ok: ok, reason: reason)
        return b
    }

    @Test func attemptRunsIsCheckedThenFails() {
        let alive = bridge(aliveAt: wallNow)
        let hourAgo = ClaudeCacheState(sessionInput: 1, sessionCached: 1, lastRequest: wallNow.addingTimeInterval(-3600),
                                       ttlMinutes: 60, lastContext: 301_010)
        func outcome(_ b: ClaudeCacheBridge, _ state: ClaudeCacheState? = nil) -> ClaudeCacheWatch.Compaction {
            ClaudeCacheWatch.outcome(state ?? hourAgo, bridge: b, now: wallNow)
        }
        var recent = hourAgo; recent.lastRequest = wallNow.addingTimeInterval(-12)
        var compacted = hourAgo; compacted.compacted = true
        var reported = alive; reported.compactedAt = wallNow
        #expect(outcome(alive) == .none)
        #expect(outcome(tried(alive, 2, "auto", nil, false)) == .running && outcome(tried(alive, 11, "auto", nil, false)) == .failed)
        #expect(outcome(tried(alive, 1, "auto", 0.5, true)) == .checking && outcome(tried(alive, 4, "auto", 3.9, true)) == .failed)
        #expect(outcome(tried(alive, 0.5, "asked", 0.4, false, "failed")) == .failed && outcome(tried(alive, 1, "retry", nil, false)) == .retrying)
        #expect(outcome(tried(alive, 1, "turnend", 0.5, true)) == .checking && outcome(tried(alive, 4, "turnend", 3.9, true)) == .failed,
                "a turn-end compaction is told like the automatic one")
        #expect(outcome(tried(alive, 1, "auto", 0.5, true), recent) == .none && outcome(tried(alive, 4, "auto", 3.9, true), compacted) == .none
                && outcome(tried(alive, 13 * 60, "auto", 13 * 60, true)) == .none)
        #expect(hourAgo.merged(with: reported).compacted == false,
                "an attempt runs up to 10 minutes, is looked for in the log 3 minutes once answered, then failed; a later request or the log's compaction ends it")
    }

    @Test func unconfirmedCompactionRetriedOnce() throws {
        let root = try scratch("retry")
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = Logs(wallNow: wallNow)
        let bridgeFolder = try folder(root, "bridge")
        let projects = try folder(root, "projects")
        let other = try folder(projects, "-work-mod")
        let lapsedID = newID()
        let lapsedLog = other.appendingPathComponent(lapsedID + ".jsonl")
        try writeLines(lapsedLog, [logs.prompt("f1", 75), logs.line("g1", 74, 300_000)])
        try setModified(lapsedLog, wallNow.addingTimeInterval(-74 * 60))
        func send(_ attempt: [String: Any], busy: Bool = false) throws {
            try report(bridgeFolder, lapsedID, ["v": 1, "code": 5, "sessionId": lapsedID, "aliveAt": logs.ms(0.2), "busy": busy,
                                                "lastAt": logs.ms(74), "context": 301_010, "compacted": true, "handled": "",
                                                "attempt": attempt])
        }
        let retryFile = bridgeFolder.appendingPathComponent(lapsedID + ".compact")
        func scan(_ watch: ClaudeCacheWatch, _ now: Date? = nil) -> ClaudeCacheWatch.Session? {
            watch.check(now: now ?? wallNow, root: projects, titleOf: { _ in nil }, bridgeFolder: bridgeFolder)
            return watch.sessions.first { $0.id == lapsedID }
        }
        func asked() -> String { (try? String(contentsOf: retryFile, encoding: .utf8)) ?? "" }
        try send(["at": logs.ms(19), "by": "auto", "done": logs.ms(18.9), "via": "api", "ok": true], busy: true)
        let watch = ClaudeCacheWatch()
        let whileBusy = scan(watch)
        let notWhileBusy = !FileManager.default.fileExists(atPath: retryFile.path)
        try send(["at": logs.ms(19), "by": "auto", "done": logs.ms(18.9), "via": "api", "ok": true])
        let retrying = scan(watch)
        let retryAsked = asked()
        let stillAsked = scan(watch, wallNow.addingTimeInterval(30))
        let askedOnce = asked() == retryAsked
        try send(["at": logs.ms(0.5), "by": "retry", "via": "command"])
        let retryRunning = scan(watch)
        try send(["at": logs.ms(5), "by": "retry", "done": logs.ms(4.9), "via": "command", "ok": true])
        let failedForGood = scan(watch)
        let noSecondRetry = asked() == retryAsked
        try FileManager.default.removeItem(at: retryFile)
        try send(["at": logs.ms(19), "by": "auto", "done": logs.ms(18.9), "via": "api", "ok": false, "reason": "skipped"])
        let vetoWatch = ClaudeCacheWatch()
        let vetoed = scan(vetoWatch)
        var vetoNotRetried = !FileManager.default.fileExists(atPath: retryFile.path)
        try send(["at": logs.ms(19), "by": "auto", "done": logs.ms(18.9), "via": "command", "ok": false, "reason": "stopped"])
        let stoppedRow = scan(ClaudeCacheWatch())
        vetoNotRetried = vetoNotRetried && stoppedRow?.compaction == .failed && !FileManager.default.fileExists(atPath: retryFile.path)
        try appendLines(lapsedLog, [logs.prompt("f2", 0.5), logs.line("g2", 0.4, 301_000)])
        let afterRequest = scan(vetoWatch)
        #expect(whileBusy?.compaction == .failed && notWhileBusy)
        #expect(retrying?.compaction == .retrying && retrying?.partner == true && (retrying?.lapsesAt ?? .distantFuture) < wallNow
                && retrying?.shown(now: wallNow) == true)
        #expect(retryAsked.hasPrefix("retry-") && retryAsked.count == 38)
        #expect(stillAsked?.compaction == .retrying && askedOnce && retryRunning?.compaction == .retrying)
        #expect(failedForGood?.compaction == .failed && noSecondRetry)
        #expect(vetoed?.compaction == .failed && vetoNotRetried)
        #expect(afterRequest?.compaction == ClaudeCacheWatch.Compaction.none && (afterRequest?.lapsesAt ?? .distantPast) > wallNow,
                "an unconfirmed compaction is retried once (not while answering, not after a veto or a stopped session's refusal), then stays listed as failed past the lapse until the next request")
    }

    @Test func triedCompactionRows() throws {
        let folder = try scratch("tried-rows")
        defer { try? FileManager.default.removeItem(at: folder) }
        let pings = ClaudeCachePings(bridgeFolder: folder)
        let alive = bridge(aliveAt: wallNow)
        let failedAt = wallNow.addingTimeInterval(-19 * 60)
        let failedRow = ClaudeCacheWatch.Session(id: pinged, name: "x", lapsesAt: wallNow.addingTimeInterval(-14 * 60), context: 301_010,
                                                 bridge: tried(alive, 19, "auto", 18.9, true), partner: true, compaction: .failed)
        let failedText = "\(clock(failedAt)) 압축 실패"
        let failedLine = pings.line(failedRow, now: wallNow)
        #expect(failedLine.left == "캐시 만료 · 301K" && failedLine.soon && !failedLine.canPing && failedLine.canCompact && failedLine.state == failedText)
        var retryRow = failedRow; retryRow.compaction = .retrying
        let retryLine = pings.line(retryRow, now: wallNow)
        #expect(retryLine.state == "압축 다시 시도 중…" && !retryLine.canCompact)
        var checking = row(tried(alive, 1, "auto", 0.5, true), true); checking.compaction = .checking
        #expect(pings.line(checking, now: wallNow).state == "압축 확인 중…" && pings.line(checking, now: wallNow).canPing)
        var running = row(tried(alive, 1, "auto", nil, false), true); running.compaction = .running
        #expect(pings.line(running, now: wallNow).state == "압축 중…" && !pings.line(running, now: wallNow).canCompact)
        var stopped = failedRow; stopped.partner = false
        #expect(pings.line(stopped, now: wallNow).state == failedText && !pings.line(stopped, now: wallNow).canPing)
        var done = failedRow; done.compaction = .none
        #expect(!done.shown(now: wallNow), "a tried compaction reads running, checking, retrying or failed; a failed one past its lapse can be compacted, not pinged")

        // An asked 압축 is followed by the plugin's attempt once taken up.
        let handover = ClaudeCachePings(bridgeFolder: folder)
        let handAt = wallNow.addingTimeInterval(60)
        try handover.compact(pinged, now: handAt)
        try handover.compact(pinged, now: handAt.addingTimeInterval(1))
        let request = try String(contentsOf: folder.appendingPathComponent(pinged + ".compact"), encoding: .utf8)
        var takenUp = alive; takenUp.compactHandled = request; takenUp.compactOK = true
        var withAttempt = takenUp
        withAttempt.attempt = .init(at: handAt.addingTimeInterval(20), by: "asked", done: nil, via: nil, ok: false, reason: nil)
        var handRow = row(withAttempt, true); handRow.compaction = .running
        let handRunning = handover.line(handRow, now: handAt.addingTimeInterval(30))
        let handAfter = handover.line(row(takenUp, true), now: handAt.addingTimeInterval(40))
        #expect(handRunning.state == "압축 중…" && !handRunning.canCompact
                && handAfter.state == clock(wallNow.addingTimeInterval(25 * 60)) + " 자동 압축 예정")

        // The Ctrl list's rows: the shown sessions, with the row's words and buttons.
        let rows = handover.rows([failedRow, done, row(alive, true)], now: wallNow)
        #expect(rows.count == 2 && rows[0].state == failedText && rows[0].canCompact && !rows[0].canPing
                && rows[1].left == "30분 남음 · 301K" && rows[1].canPing && !rows[1].keeping && rows[1].canKeep)
    }

    @Test func pingTimeoutClearsAfterGraceAndNewActivity() throws {
        let folder = try scratch("ping-timeout")
        defer { try? FileManager.default.removeItem(at: folder) }
        let pings = ClaudeCachePings(bridgeFolder: folder)
        let alive = bridge(aliveAt: wallNow)
        let compactAt = clock(wallNow.addingTimeInterval(25 * 60))

        // 1. Pending (<120s) -> timed out (120..<150s) -> forgotten (>=150s) so state and older-build update hint unstick.
        try pings.ask(pinged, now: wallNow)
        let waiting = pings.line(row(alive, true), now: wallNow.addingTimeInterval(60))
        #expect(waiting.state == "핑 보내는 중…" && !waiting.canPing)
        let timedOut = pings.line(row(alive, true), now: wallNow.addingTimeInterval(125))
        #expect(timedOut.state == "확장이 답하지 않음" && timedOut.canPing)
        let cleared = pings.line(row(alive, true), now: wallNow.addingTimeInterval(150))
        #expect(cleared.state == compactAt + " 자동 압축 예정" && cleared.canPing)
        var older = alive; older.code = ClaudeCacheWatch.reloadHintCode - 1
        #expect(pings.line(row(older, true), now: wallNow.addingTimeInterval(151)).state == ClaudeCachePings.updateText)

        // 2. A newer automatic ping succeeding after asked.at clears the pending ask immediately.
        let ask2 = wallNow.addingTimeInterval(200)
        try pings.ask(pinged, now: ask2)
        var autoPinged = alive
        autoPinged.pingAt = ask2.addingTimeInterval(20)
        autoPinged.pingOK = true
        autoPinged.pingAuto = true
        let afterAuto = pings.line(row(autoPinged, true), now: ask2.addingTimeInterval(30))
        #expect(afterAuto.state == clock(ask2.addingTimeInterval(20)) + " 자동 핑함" && afterAuto.canPing)

        // 3. Session lapse clears pending ask.
        let ask3 = wallNow.addingTimeInterval(300)
        try pings.ask(pinged, now: ask3)
        let lapsedSession = ClaudeCacheWatch.Session(id: pinged, name: "x", lapsesAt: ask3.addingTimeInterval(5),
                                                     context: 301_010, bridge: alive, partner: true, compaction: .failed)
        _ = pings.line(lapsedSession, now: ask3.addingTimeInterval(10))
        // After lapse cleared asked[id], a fresh alive session row is not stuck on "핑 보내는 중…".
        #expect(pings.line(row(alive, true), now: ask3.addingTimeInterval(15)).state == compactAt + " 자동 압축 예정")
    }
}

// MARK: - turn-end compaction

private func said(_ type: String, _ stop: String? = nil, _ content: String = "text", side: Bool = false, meta: Bool = false) -> String {
    json(["type": type, "isSidechain": side, "isMeta": meta,
          "message": ["role": type, "stop_reason": stop.map { $0 as Any } ?? NSNull(), "content": [["type": content]]]])
}

private func sys(_ subtype: String) -> String { json(["type": "system", "subtype": subtype]) }

private let prompt = said("user")
private let answered = said("assistant", "end_turn")
private let closing = sys("stop_hook_summary")

@Suite struct ClaudeTurnEndChecks {
    @Test func turnEndDetection() throws {
        let project = try scratch("turnend-detect")
        defer { try? FileManager.default.removeItem(at: project) }
        func ended(_ name: String, _ lines: [String], quietSeconds: Double = 0) throws -> Bool {
            let path = project.appendingPathComponent(name + ".jsonl")
            try writeLines(path, lines)
            try setModified(path, Date().addingTimeInterval(-quietSeconds))
            return ClaudeCacheWatch.turnEnded(log: path.path, now: Date())
        }
        #expect(try ended("a", [prompt, said("assistant", "tool_use", "tool_use"), said("user", nil, "tool_result"), answered, closing]))
        #expect(try !ended("b", [prompt, said("assistant", "tool_use", "tool_use"), said("user", nil, "tool_result")]))
        #expect(try !ended("c", [prompt, answered, closing, prompt]))
        #expect(try ended("d", [prompt, answered, closing, said("user", meta: true), prompt, sys("local_command"), json(["type": "custom-title"])]))
        #expect(try !ended("e", [prompt, answered]) && ended("f", [prompt, answered], quietSeconds: 20))
        #expect(try ended("g", [prompt, answered, closing, said("assistant", "tool_use", "tool_use", side: true)]))
        #expect(try !ended("h", [prompt, said("assistant", "max_tokens"), closing]))
        #expect(try !ended("i", [prompt, answered, closing, "{ half a line"])
                && !ClaudeCacheWatch.turnEnded(log: project.appendingPathComponent("none.jsonl").path, now: Date()),
                "a main turn counts as ended on an answer that ended it (closed by the stop hooks, or a quiet log) or a lone slash command; never on a prompt, a tool's result or another stop")
    }

    /// The Windows `Asked`/`Fresh`/`Log` helpers around one session.
    fileprivate final class Rig {
        let root: URL, endRoot: URL, endProject: URL, endBridge: URL
        let logs = Logs(wallNow: wholeNow())
        let endID = newID()
        var endLog: URL { endProject.appendingPathComponent(endID + ".jsonl") }
        var endFile: URL { endBridge.appendingPathComponent(endID + ".compact") }
        init() throws {
            root = try scratch("turnend")
            endRoot = try folder(root, "turnend-root")
            endProject = try folder(endRoot, "-work-end")
            endBridge = try folder(root, "turnend-bridge")
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func log(_ lines: [String], quiet: Double = 3) throws {
            try writeLines(endLog, lines)
            try setModified(endLog, Date().addingTimeInterval(-quiet * 60))
        }

        func asked(_ watch: ClaudeCacheWatch, code: Int = 7, context: Int64 = 450_000, busy: Bool = false, compacted: Bool = false,
                   attempt: [String: Any]? = nil, handled: String = "", lastAgo: Double = 3.3, threshold: Int64 = 0) throws -> Int {
            var object: [String: Any] = ["v": 1, "code": code, "sessionId": endID, "aliveAt": logs.ms(0.1), "busy": busy,
                                         "lastAt": logs.ms(lastAgo), "context": context, "compacted": compacted, "handled": "",
                                         "compactHandled": handled, "threshold": threshold]
            if let attempt { object["attempt"] = attempt }
            try report(endBridge, endID, object)
            return watch.turnEnds(now: Date(), root: endRoot, bridgeFolder: endBridge)
        }

        func fresh(_ ask: (ClaudeCacheWatch) throws -> Int) rethrows -> Int {
            try? FileManager.default.removeItem(at: endFile)
            return try ask(ClaudeCacheWatch())
        }

        func request() -> String { (try? String(contentsOf: endFile, encoding: .utf8)) ?? "" }
    }

    static let started = json(["type": "user", "message": ["role": "user", "content": [[
        "type": "tool_result", "content": "Command running in background with ID: b9xdqrwee. Output is being written to: x"]]]])
    // Written by hand: the engine keeps "<" as it is.
    static let notified = #"{"type":"user","message":{"role":"user","content":"<task-notification>\n<task-id>b9xdqrwee</task-id>\n<status>completed</status>\n</task-notification>"}}"#

    @Test func asksALargeSessionOncePerTurn() throws {
        let r = try Rig()
        try r.log([prompt, answered, closing])
        let watch = ClaudeCacheWatch()
        let first = try r.asked(watch)
        let request = r.request()
        let again = try r.asked(watch, handled: request)
        let nextTurn = try r.asked(watch, handled: request, lastAgo: 3.1)
        let ownBuild = try r.fresh { try r.asked($0, code: ClaudeCacheWatch.turnEndOwnCode) }
        let ownBuild9 = try r.fresh { try r.asked($0, code: ClaudeCacheWatch.turnEndAskedAgainCode - 1) }
        let build10 = try r.fresh { try r.asked($0, code: ClaudeCacheWatch.turnEndAskedAgainCode) }
        let at310 = try r.fresh { try r.asked($0, code: ClaudeCacheWatch.turnEndAskedAgainCode, context: 310_000) }
        let at290 = try r.fresh { try r.asked($0, code: ClaudeCacheWatch.turnEndAskedAgainCode, context: 290_000) }
        let own380 = try r.fresh { try r.asked($0, code: ClaudeCacheWatch.turnEndAskedAgainCode - 1, context: 380_000) }
        let own420 = try r.fresh { try r.asked($0, code: ClaudeCacheWatch.turnEndAskedAgainCode - 1, context: 420_000) }
        let noCompactBuild = try r.fresh { try r.asked($0, code: ClaudeCacheWatch.compactCodeNeeded - 1) }
        let small = try r.fresh { try r.asked($0, context: ClaudeCacheWatch.turnEndAt - 1) }
        let answering = try r.fresh { try r.asked($0, busy: true) }
        let done = try r.fresh { try r.asked($0, compacted: true) }
        let triedSince = try r.fresh { try r.asked($0, attempt: ["at": r.logs.ms(0.2), "by": "auto", "via": "api"]) }
        try r.log([prompt, answered, closing])
        try "someone-else".write(to: r.endFile, atomically: false, encoding: .utf8)
        let pending = try r.asked(ClaudeCacheWatch(), handled: "older")
        let pendingKept = r.request() == "someone-else"
        try r.log([prompt])
        let underWay = try r.fresh { try r.asked($0) }
        #expect(first == 1 && request.hasPrefix(ClaudeCacheWatch.turnEndPrefix) && request.count == ClaudeCacheWatch.turnEndPrefix.count + 32)
        #expect(again == 0 && nextTurn == 1)
        #expect(ownBuild == 0 && ownBuild9 == 0 && build10 == 1 && ClaudeCacheWatch.turnEndAt == 300_000 && at310 == 1 && at290 == 0
                && own380 == 1 && own420 == 0)
        #expect(noCompactBuild == 0 && small == 0 && answering == 0 && done == 0 && triedSince == 0)
        #expect(pending == 0 && pendingKept && underWay == 0,
                "the overlay asks a large session on builds 4 to 7 and 10 on once per turn, when its log shows the turn ended and nothing else is under way")
    }

    @Test func waitsForQuietAndBackgroundWork() throws {
        let r = try Rig()
        // 2 minutes of quiet after the answer first, and no background work still under way; within 30k of the engine's
        // threshold, at once and whatever runs.
        try r.log([prompt, answered, closing], quiet: 1)
        let tooSoon = try r.fresh { try r.asked($0, lastAgo: 1.3) }
        let nearSoon = try r.fresh { try r.asked($0, context: 440_000, lastAgo: 1.3, threshold: 467_000) }
        let notNear = try r.fresh { try r.asked($0, context: 436_000, lastAgo: 1.3, threshold: 467_000) }
        try r.log([prompt, said("assistant", "tool_use", "tool_use"), Self.started, answered, closing])
        let heldWatch = ClaudeCacheWatch()
        let held = try r.fresh { _ in try r.asked(heldWatch) }
        let heldNear = try r.fresh { try r.asked($0, context: 440_000, threshold: 467_000) }
        try r.log([prompt, said("assistant", "tool_use", "tool_use"), Self.started, answered, closing, Self.notified, answered, closing])
        let heldDone = try r.fresh { _ in try r.asked(heldWatch) }
        #expect(tooSoon == 0 && nearSoon == 1 && notNear == 0 && held == 0 && heldNear == 1 && heldDone == 1,
                "asked after 2 minutes of quiet and not while background work waits for its end, but at once near the engine's threshold")
    }

    @Test func backgroundWorkFromItsStartUntilItsEnd() {
        let work = [
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"Command running in background with ID: boo03go6h. Output is being written to: C:\\x"}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":[{"type":"text","text":"Async agent launched successfully. (This tool result is internal metadata — never quote it.)\nagentId: a161be9ab67bb32b9 (internal ID)"}]}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"Monitor started (task byxo93vxe, expires in 20m unless the source ends first)"}]}}"#,
        ]
        func done(_ id: String, _ status: String) -> String {
            #"{"type":"user","message":{"content":"<task-notification>\n<task-id>"# + id + #"</task-id>\n<output-file>x</output-file>\n<status>"#
                + status + #"</status>\n</task-notification>"}}"#
        }
        let side = #"{"isSidechain":true,"type":"user","message":{"content":"Command running in background with ID: bside0001."}}"#
        #expect(ClaudeCacheWatch.workUnderWay([work[0]]) && ClaudeCacheWatch.workUnderWay([work[1]]) && ClaudeCacheWatch.workUnderWay([work[2]]))
        #expect(!ClaudeCacheWatch.workUnderWay(work + [done("boo03go6h", "completed"), done("a161be9ab67bb32b9", "failed"), done("byxo93vxe", "killed")]))
        #expect(ClaudeCacheWatch.workUnderWay(work + [done("boo03go6h", "completed"), done("a161be9ab67bb32b9", "stopped")]))
        #expect(ClaudeCacheWatch.workUnderWay([work[0], done("byxo93vxe", "completed")]) && !ClaudeCacheWatch.workUnderWay([side])
                && !ClaudeCacheWatch.workUnderWay([prompt, answered]),
                "background work is under way from its start (a command, an agent, a Monitor) until its end notification")
    }

    @Test func pauseLineAfterThreeMinutes() throws {
        let r = try Rig()
        func answer(_ text: String) -> String {
            #"{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":""# + text + #""}]}}"#
        }
        let pauseAnswer = answer("돌고 있는 백그라운드 작업은 없음. 지금 /compact 하기 좋음.")
        let pauseMidAnswer = answer(#"지금 /compact 하기 좋음.\n\n남은 일은 없음."#)
        let quotedAnswer = answer(#"\"지금 /compact 하기 좋음\"이 뜬 경우를 말함."#)
        let stopFeedback = #"{"type":"user","isMeta":true,"message":{"role":"user","content":"Stop hook feedback: x"}}"#
        func pause(_ lines: [String], code: Int = 10, context: Int64 = 200_000, quiet: Double = 3.1) throws -> Int {
            try r.log(lines, quiet: quiet)
            return try r.fresh { try r.asked($0, code: code, context: context, threshold: 467_000) }
        }
        let paused = try pause([prompt, pauseAnswer, closing])
        let pausedMid = try pause([prompt, pauseMidAnswer, closing])
        let quoted = try pause([prompt, quotedAnswer, closing])
        let pausedSmall = try pause([prompt, pauseAnswer, closing], context: ClaudeCacheWatch.largeContext - 1)
        let pausedWork = try pause([prompt, said("assistant", "tool_use", "tool_use"), Self.started, pauseAnswer, closing])
        let pausedOwn = try pause([prompt, pauseAnswer, closing], code: 9)
        let pausedOwnLarge = try pause([prompt, pauseAnswer, closing], code: 9, context: 450_000)
        let pausedLarge = try pause([prompt, pauseAnswer, closing], context: 450_000, quiet: 0)
        let pausedSoon = try pause([prompt, pauseAnswer, closing], quiet: 2.5)
        let pausedLargeSoon = try pause([prompt, pauseAnswer, closing], context: 400_000, quiet: 2.5)
        let pausedThenHook = try pause([prompt, pauseAnswer, closing, stopFeedback, answered, closing])
        let pausedLastTurn = try pause([prompt, pauseAnswer, closing, prompt, answered, closing])
        let got: [Int] = [paused, pausedMid, quoted, pausedSmall, pausedWork, pausedOwn, pausedOwnLarge, pausedLarge, pausedThenHook,
                          pausedLastTurn, pausedSoon, pausedLargeSoon]
        #expect(got == [1, 1, 0, 0, 0, 1, 0, 1, 1, 0, 0, 0],
                "an answer that says \"지금 /compact 하기 좋음\" is compacted after 3 min quiet from 150k (at once near the threshold), not while background work runs, not when only quoted or said a turn before")
    }

    @Test func staleRequestWithdrawn() throws {
        let r = try Rig()
        let wallNow = r.logs.wallNow
        // 1: withdrawn and gone, 0: kept, -1: neither.
        func stale(_ lastAgo: Double, compactedAgo: Double? = nil, handled: String = "", request: String = "turnend-0123456789abcdef") throws -> Int {
            try request.write(to: r.endFile, atomically: false, encoding: .utf8)
            try setModified(r.endFile, wallNow.addingTimeInterval(-60))
            var b = bridge(aliveAt: wallNow, lastAt: r.logs.date(lastAgo))
            b.compactedAt = compactedAgo.map { r.logs.date($0) }
            b.compactHandled = handled
            let gone = ClaudeCacheWatch.withdrawStale(id: r.endID, bridge: b, bridgeFolder: r.endBridge)
            let exists = FileManager.default.fileExists(atPath: r.endFile.path)
            return gone && !exists ? 1 : !gone && exists ? 0 : -1
        }
        let results: [Int] = [try stale(0.5), try stale(1.05), try stale(1 - 1.0 / 60), try stale(1.05, compactedAgo: 0.5),
                       try stale(1.05, compactedAgo: 3), try stale(0.5, handled: "turnend-0123456789abcdef"),
                       try stale(0.5, request: "asked-0123")]
        // Through the scan, as on 11-13: the session answering a new turn (busy) when the overlay looks.
        try r.log([prompt, answered, closing])
        try "turnend-0123456789abcdef".write(to: r.endFile, atomically: false, encoding: .utf8)
        try setModified(r.endFile, wallNow.addingTimeInterval(-60))
        let scanAsked = try r.asked(ClaudeCacheWatch(), busy: true, lastAgo: 0.5)
        let scanGone = !FileManager.default.fileExists(atPath: r.endFile.path)
        #expect(results == [1, 0, 0, 1, 0, 0, 0] && scanAsked == 0 && scanGone,
                "a request not taken up before the session's next request or a compaction is withdrawn, not run a turn late")
    }
}

// MARK: - token renewal pace

@Suite struct ClaudeRenewalGateChecks {
    @Test func renewalTriedAtMostEveryThirtyMinutes() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = Int64(start.timeIntervalSince1970 * 1000) + 5 * 60_000 // 5 minutes left, never renewed
        var next = Date.distantPast
        var runs: [[String]] = []
        func tick(_ minutes: Double) -> String? {
            ClaudeUsage.renewGated(now: start.addingTimeInterval(minutes * 60), next: &next, readExpiry: { expiry },
                                   run: { arguments, _ in runs.append(arguments) })
        }
        let first = tick(0)
        let soon = tick(2)
        let later = tick(29)
        let thirty = tick(30)
        #expect(first != nil && soon == nil && later == nil && thirty != nil)
        #expect(runs.count == 4 && runs[0] == ClaudeUsage.statusCommand && runs[1] == ClaudeUsage.tinyRequest,
                "status, then one tiny request, at most once per 30 minutes near expiry (Windows RenewRetry)")
        var farNext = Date.distantPast
        runs = []
        let far = ClaudeUsage.renewGated(now: start, next: &farNext, readExpiry: { expiry + 3_600_000 }, run: { a, _ in runs.append(a) })
        #expect(far == nil && runs.isEmpty && farNext == .distantPast, "far from expiry nothing runs and the pace is not moved")
    }
}
