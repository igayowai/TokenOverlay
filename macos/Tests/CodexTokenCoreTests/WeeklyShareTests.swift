import Foundation
import Testing
@testable import CodexTokenCore

/// Shared helpers for the weekly split checks: a fresh temporary folder per test, JSON text, ISO times.
enum WeeklyFixture {
    static func folder(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("weekly-\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func json(_ value: Any) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]), encoding: .utf8)!
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func write(_ text: String, _ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func append(_ text: String, _ url: URL) {
        let handle = try! FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        try? handle.close()
    }

    static func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
}

/// Ported from ClaudeChecks.cs (Windows): the Claude week split by device — attribution, history and log parsing, the
/// monitor over real files, presence, the Drive share (other devices, weights, people, joiners) and the usage API.
@Suite struct ClaudeWeeklySplitChecks {
    static let H: Int64 = 3_600_000
    func s(_ hours: Double, _ percent: Int) -> WeeklySample { WeeklySample(Int64(hours * Double(Self.H)), percent) }
    func a(_ hours: Double, _ tokens: Int64 = 1000) -> WeeklyActivity { WeeklyActivity(Int64(hours * Double(Self.H)), tokens) }

    /// ClaudeChecks' Assistant(): a logged response `at` seconds after 2026-10-05T00:00:00Z.
    static let base = ISO8601DateFormatter().date(from: "2026-10-05T00:00:00Z")!
    static func assistant(_ id: String, _ at: Double, _ input: Int64, _ create: Int64, _ read: Int64, _ output: Int64) -> String {
        WeeklyFixture.json(["type": "assistant", "isSidechain": false, "timestamp": WeeklyFixture.iso(base.addingTimeInterval(at)),
                            "message": ["id": id, "stop_reason": "end_turn", "usage": ["input_tokens": input, "cache_creation_input_tokens": create,
                                                                                         "cache_read_input_tokens": read, "output_tokens": output, "speed": "standard"]]])
    }

    let now = ISO8601DateFormatter().date(from: "2026-10-05T10:00:00Z")!
    func t(_ hoursAgo: Double) -> Int64 { now.addingTimeInterval(-hoursAgo * 3600).milliseconds }
    func sample(_ hoursAgo: Double, _ sd: Int, org: String = "o") -> String { WeeklyFixture.json(["t": t(hoursAgo), "org": org, "u": ["fh": 0, "sd": sd]]) }
    func history(_ samples: [String]) -> String { "{\"version\":2,\"samples\":[" + samples.joined(separator: ",") + "]}" }

    @Test func attribution() {
        let weeks = WeeklyUsageMath.windows([s(0, 5), s(1, 8), s(2, 8), s(3, 14), s(4, 20), s(5, 2), s(6, 7)],
                                            [a(0.5), a(0.9), a(3.5, 2000), a(4.8), a(5.5)])
        // Rise during this PC's activity is this PC's (3+6), rise while idle is not, first reading is nobody's.
        #expect(weeks.count == 2 && weeks[0] == WeeklyWindow(startMs: 0, endMs: 5 * Self.H, account: 20, thisPc: 9, tokens: 5000))
        // A falling percent starts a new week; what it already shows is this PC's if this PC was active.
        #expect(weeks[1] == WeeklyWindow(startMs: 5 * Self.H, endMs: nil, account: 7, thisPc: 7, tokens: 1000))
        #expect(WeeklyUsageMath.windows([s(0, 0), s(1, 0), s(2, 4)], [a(0.98)])[0].thisPc == 4, "within the lag")
        let chat = WeeklyUsageMath.windows([s(0, 0), s(1, 0), s(2, 4), s(3, 9)], [], presence: [Int64(1.5 * Double(Self.H))])[0]
        #expect(chat.thisPc == 4 && chat.tokens == 0, "the Claude window in front credits the rise without tokens")
        let late = WeeklyUsageMath.windows([s(0, 0), s(1, 0), s(2, 4)], [a(0.8)])[0]
        #expect(late.thisPc == 0 && late.tokens == 1000, "a rise long after the last response is someone else's")
        #expect(WeeklyUsageMath.windows([], [a(1)]).isEmpty)
        let one = WeeklyUsageMath.windows([s(0, 3)], [])
        #expect(one.count == 1 && one[0].account == 3 && one[0].thisPc == 0)
    }

    @Test func historyAndLogLines() {
        let H = Self.H
        let text = WeeklyFixture.json(["version": 2, "samples": [
            ["t": 3 * H, "org": "a", "u": ["fh": 1, "sd": 9.6]], ["t": 1 * H, "org": "a", "u": ["fh": 0, "sd": 2]],
            ["t": 2 * H, "org": "b", "u": ["fh": 0, "sd": 50]], ["t": 4 * H, "org": "a", "u": ["fh": 0]]]])
        // Sorted by time, rounded, other accounts and readings without a weekly value dropped.
        #expect(WeeklyUsageMath.parseHistory(text) == [WeeklySample(1 * H, 2), WeeklySample(3 * H, 10)])
        #expect(WeeklyUsageMath.parseHistory("{}").isEmpty && WeeklyUsageMath.parseHistory("[]").isEmpty)
        let logged = WeeklyUsageMath.parseLogLine(Self.assistant("w1", 60, 2, 100, 1000, 50))
        #expect(logged?.activity.tokens == 1152 && logged?.activity.atMs == ISO8601DateFormatter().date(from: "2026-10-05T00:01:00Z")!.milliseconds)
        #expect(WeeklyUsageMath.parseLogLine(WeeklyFixture.json(["type": "user", "message": ["role": "user"]])) == nil)
        #expect(WeeklyUsageMath.parseLogLine("not json") == nil)
        #expect(WeeklyUsageMath.parseLogLine(Self.assistant("w2", 1, 1, 0, 0, 1))?.key == "w2|")
    }

    @Test func monitorOverRealFiles() {
        let root = WeeklyFixture.folder("claude")
        let projects = root.appendingPathComponent("projects")
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        WeeklyFixture.write(history([sample(30, 40), sample(20, 46), sample(10, 3), sample(1, 9)]), historyFile)
        // A response 25 h ago (last week, while 40→46) and one 2 h ago (this week, while 3→9).
        let log = projects.appendingPathComponent("p/s.jsonl")
        WeeklyFixture.write(Self.assistant("x1", 10 * 3600 - 25 * 3600, 1, 0, 0, 100) + "\n" + Self.assistant("x2", 10 * 3600 - 2 * 3600, 1, 0, 0, 200) + "\n", log)
        let store = root.appendingPathComponent("weekly-usage.json")
        let monitor = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: store)
        monitor.update(now)
        let w = monitor.lastWindows
        #expect(w.count == 2 && w[0].account == 46 && w[0].thisPc == 6 && w[0].tokens == 101 && w[1].account == 9 && w[1].thisPc == 6 && w[1].tokens == 201)
        #expect(monitor.line == "이번주 \(WeeklySplit.since(Date(milliseconds: w[1].startMs)))~ · 나 6% · 다른 곳 3% · 계정 9%")
        #expect(WeeklyFixture.read(store).contains("\"thisPcPercent\":6"), "the finished week is written to the overlay's own file")
        WeeklyFixture.append(Self.assistant("x3", 10 * 3600 - 1800, 1, 0, 0, 300) + "\n", log)
        WeeklyFixture.write(history([sample(30, 40), sample(20, 46), sample(10, 3), sample(1, 9), sample(0.1, 12)]), historyFile)
        monitor.update(now)
        #expect(monitor.lastWindows[1].account == 12 && monitor.lastWindows[1].thisPc == 9 && monitor.lastWindows[1].tokens == 502,
                "new log lines and readings extend the running week")
        try? FileManager.default.removeItem(at: log)
        let reopened = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: store)
        reopened.update(now)
        #expect(reopened.lastWindows[0].thisPc == 6 && reopened.lastWindows[0].tokens == 101 && reopened.lastWindows[1].thisPc == 0 && reopened.line != nil,
                "after the logs are gone the finished week keeps its stored value")
        reopened.update(now.addingTimeInterval(8 * 86400))
        #expect(reopened.line == nil, "readings older than a week show nothing")
        // Presence survives a restart through the store: a chat 4 h ago is credited again after reopening.
        WeeklyFixture.write(history([sample(30, 40), sample(20, 46), sample(10, 3), sample(5, 3), sample(1, 9)]), historyFile)
        let chatting = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: store)
        chatting.notePresence(now.addingTimeInterval(-4 * 3600))
        chatting.update(now)
        #expect(chatting.lastWindows[1].account == 9 && chatting.lastWindows[1].thisPc == 6 && chatting.lastWindows[1].tokens == 0)
        chatting.flush()
        let afterRestart = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: store)
        afterRestart.update(now)
        #expect(afterRestart.lastWindows[1].thisPc == 6 && WeeklyFixture.read(store).contains("\"presence\""), "presence minutes are stored and reloaded")
    }

    /// The share: another device's minutes, names from the device manager, weights, more devices, a device joining mid-week.
    @Test func shareWithOtherDevices() {
        let root = WeeklyFixture.folder("claude-share")
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        WeeklyFixture.write(history([sample(30, 40), sample(20, 46), sample(10, 3), sample(5, 3), sample(1, 9)]), historyFile)
        let shareDir = root.appendingPathComponent("share")
        let laptopMinute = now.addingTimeInterval(-4 * 3600).milliseconds / 60_000
        WeeklyFixture.write(WeeklyFixture.json(["device": "LAPTOP", "minutes": [[laptopMinute, laptopMinute + 2]]]), shareDir.appendingPathComponent("LAPTOP.claude.json"))
        let shared = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("projects"),
                                        store: root.appendingPathComponent("shared-store.json"),
                                        share: { DriveShare(folder: shareDir, device: "PC1") })
        shared.notePresence(now.addingTimeInterval(-9 * 3600))
        shared.update(now)
        #expect(shared.lastWindows[1].thisPc == 6 && shared.lastWindows[1].thisPcOnly == 0)
        #expect(shared.line?.hasSuffix("~ · PC1 0% · LAPTOP 6% · 다른 곳 3% · 계정 9%") == true)
        #expect(WeeklyFixture.read(shareDir.appendingPathComponent("PC1.claude.json")).contains("\"minutes\":[["), "this PC's own minutes are written")
        DriveShare(folder: shareDir, device: "PC1").rename("LAPTOP", "랩탑")
        shared.update(now.addingTimeInterval(1))
        #expect(shared.line?.hasSuffix("~ · PC1 0% · 랩탑 6% · 다른 곳 3% · 계정 9%") == true, "a name given in the device manager shows in the line")

        // Both devices busy in the 3→9 stretch: this PC made a response of weight 100 three hours ago, the laptop 200.
        let bothDir = root.appendingPathComponent("share-both")
        let bothProjects = root.appendingPathComponent("projects-both")
        WeeklyFixture.write(Self.assistant("y1", 10 * 3600 - 3 * 3600, 100, 0, 0, 0) + "\n", bothProjects.appendingPathComponent("p/s.jsonl"))
        WeeklyFixture.write(WeeklyFixture.json(["device": "LAPTOP", "minutes": [[laptopMinute, laptopMinute + 2]]]), bothDir.appendingPathComponent("LAPTOP.claude.json"))
        let both = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: bothProjects, store: root.appendingPathComponent("both-store.json"),
                                      share: { DriveShare(folder: bothDir, device: "PC1") })
        both.update(now)
        #expect(both.lastWindows[1].thisPcOnly == 6 && both.line?.hasSuffix("~ · PC1 6% · 랩탑 0% · 다른 곳 3% · 계정 9%") == true,
                "a device that writes no weights leaves a shared rise with this PC")
        WeeklyFixture.write(WeeklyFixture.json(["device": "LAPTOP", "minutes": [[laptopMinute, laptopMinute + 2]], "weights": [[laptopMinute, 200]]]),
                            bothDir.appendingPathComponent("LAPTOP.claude.json"))
        both.update(now.addingTimeInterval(2))
        #expect(both.lastWindows[1].thisPc == 6 && both.lastWindows[1].thisPcOnly == 2 && both.line?.hasSuffix("~ · PC1 2% · 랩탑 4% · 다른 곳 3% · 계정 9%") == true,
                "with both devices busy the rise is shared by weight (100 : 200)")
        #expect(WeeklyFixture.read(bothDir.appendingPathComponent("PC1.claude.json")).contains("\"weights\":[["))
        // A third device (weight 300) gets its own part, the last busy first; one busy only before this week is left off.
        WeeklyFixture.write(WeeklyFixture.json(["device": "TABLET", "minutes": [[laptopMinute + 1, laptopMinute + 3]], "weights": [[laptopMinute + 1, 300]]]),
                            bothDir.appendingPathComponent("TABLET.claude.json"))
        let oldMinute = now.addingTimeInterval(-8 * 86400).milliseconds / 60_000
        WeeklyFixture.write(WeeklyFixture.json(["device": "OLD", "minutes": [[oldMinute, oldMinute + 5]]]), bothDir.appendingPathComponent("OLD.claude.json"))
        both.update(now.addingTimeInterval(3))
        #expect(both.lastWindows[1].thisPcOnly == 1 && both.line?.hasSuffix("~ · PC1 1% · TABLET 3% · 랩탑 2% · 다른 곳 3% · 계정 9%") == true)
        #expect(both.line.flatMap(WeeklySplit.parseLine)?.parts.count == 4)

        // A device that joined mid-week: the PC it shares with read 3% → 9% while busy, so that rise is "my other device".
        let joinDir = root.appendingPathComponent("share-join")
        let lateHistory = root.appendingPathComponent("late-history.json")
        WeeklyFixture.write(history([sample(1, 9), sample(0.5, 9)]), lateHistory)
        WeeklyFixture.write(WeeklyFixture.json(["device": "PC0", "minutes": [[laptopMinute, laptopMinute + 2]],
                                                "readings": [[t(10), 3], [t(5), 3], [t(1), 9]]]), joinDir.appendingPathComponent("PC0.claude.json"))
        let lonely = WeeklyUsageMonitor(historyFiles: { [lateHistory] }, projects: root.appendingPathComponent("projects-none"), store: nil)
        lonely.update(now)
        let joining = WeeklyUsageMonitor(historyFiles: { [lateHistory] }, projects: root.appendingPathComponent("projects-none"), store: nil,
                                         share: { DriveShare(folder: joinDir, device: "NEW") })
        joining.update(now)
        #expect(lonely.line?.hasSuffix("~ · 나 0% · 다른 곳 9% · 계정 9%") == true)
        #expect(joining.line?.hasSuffix("~ · NEW 0% · PC0 6% · 다른 곳 3% · 계정 9%") == true)
        #expect(WeeklyFixture.read(joinDir.appendingPathComponent("NEW.claude.json")).contains("\"readings\":[["))
    }

    @Test func deviceParts() {
        func parts(_ p: [WeeklySplit.Part]?) -> [String]? { p?.map { "\($0.name)\($0.percent)" } }
        #expect(parts(WeeklySplit.deviceParts(mine: 6, own: 2, devices: [("A", 1.5, true), ("B", 1.5, true), ("C", 0, false)])) == ["A2", "B2"])
        #expect(parts(WeeklySplit.deviceParts(mine: 5, own: 2, devices: [("A", 0, true)])) == ["A3"])
        let even = parts(WeeklySplit.deviceParts(mine: 6, own: 1, devices: [("A", 3, true), ("B", 3, true)]))
        #expect(even == ["A2", "B3"] || even == ["A3", "B2"])
        #expect(WeeklySplit.deviceParts(mine: 9, own: 1, devices: (1...5).map { ("D\($0)", 1.0, true) }) == nil)
        #expect(WeeklyUsageMath.line(WeeklyWindow(startMs: 0, endMs: nil, account: 9, thisPc: 6, tokens: 0, thisPcOnly: 1), names: .init("PC", "내 다른 기기"))
            .hasSuffix("~ · PC 1% · 내 다른 기기 5% · 다른 곳 3% · 계정 9%"))
    }

    @Test func otherPeople() {
        let H = Double(Self.H)
        let w1 = WeeklyUsageMath.windows([s(0, 0), s(1, 3), s(2, 3), s(3, 8), s(4, 10)], [a(0.5)], people: [WeeklyParty(seen: [Int64(2.5 * H)], weights: [])])
        #expect(w1.count == 1 && w1[0].account == 10 && w1[0].thisPc == 3 && w1[0].people == [5])
        let w2 = WeeklyUsageMath.windows([s(0, 0), s(1, 6)], [WeeklyActivity(Int64(0.5 * H), 100, weight: 100)],
                                         people: [WeeklyParty(seen: [Int64(0.6 * H)], weights: [(Int64(0.6 * H), 200)])])
        #expect(w2[0].thisPc == 2 && w2[0].people == [4], "both weighted → by weight")
        let w3 = WeeklyUsageMath.windows([s(0, 0), s(1, 6)], [], presence: [Int64(0.5 * H)],
                                         people: [WeeklyParty(seen: [Int64(0.6 * H)], weights: [(Int64(0.6 * H), 200)])])
        #expect(w3[0].thisPc == 6 && w3[0].people == [0], "this PC busy without a weight keeps it")
        let w4 = WeeklyUsageMath.windows([s(0, 0), s(1, 6)], [], people: [WeeklyParty(seen: [Int64(0.5 * H)], weights: []),
                                                                         WeeklyParty(seen: [Int64(0.6 * H)], weights: [])])
        #expect(w4[0].thisPc == 0 && w4[0].people == [3, 3], "two people without weights share evenly")
        let personLine = WeeklyUsageMath.line(WeeklyWindow(startMs: 0, endMs: nil, account: 38, thisPc: 10, tokens: 0, people: [20]), people: ["친구1"])
        #expect(personLine.hasSuffix("~ · 나 10% · @친구1 20% · 다른 곳 8% · 계정 38%"))
        let read = WeeklySplit.parseLine(WeeklyUsageMath.line(WeeklyWindow(startMs: 0, endMs: nil, account: 38, thisPc: 31, tokens: 0, thisPcOnly: 22, people: [5, 1]),
                                                              names: .init("PC", "@랩탑"), people: ["친구1", "친구2"]))
        #expect(read?.people == 2 && read?.parts == [.init("PC", 22), .init("랩탑", 9), .init("친구1", 5), .init("친구2", 1), .init("다른 곳", 1)])
    }

    /// Another person's device read through the share gets its own part; the bug report names what each device gave.
    @Test func friendThroughTheShare() {
        let root = WeeklyFixture.folder("claude-friend")
        let friendDir = root.appendingPathComponent("share-friend")
        let friendHistory = root.appendingPathComponent("friend-history.json")
        WeeklyFixture.write(history([sample(10, 3), sample(5, 3), sample(3, 5), sample(1, 9)]), friendHistory)
        let friendMinute = now.addingTimeInterval(-2 * 3600).milliseconds / 60_000
        WeeklyFixture.write(WeeklyFixture.json(["device": "FRIEND", "minutes": [[friendMinute, friendMinute + 1]]]), friendDir.appendingPathComponent("FRIEND.claude.json"))
        DriveShare(folder: friendDir, device: "PC1").setOwner("FRIEND", "친구1")
        let withFriend = WeeklyUsageMonitor(historyFiles: { [friendHistory] }, projects: root.appendingPathComponent("none"), store: nil,
                                            share: { DriveShare(folder: friendDir, device: "PC1") })
        withFriend.notePresence(now.addingTimeInterval(-4.5 * 3600))
        withFriend.update(now)
        #expect(withFriend.line?.hasSuffix("~ · 나 2% · @친구1 4% · 다른 곳 3% · 계정 9%") == true)
        #expect(withFriend.shareNote.hasPrefix("wrote minutes ") && withFriend.shareNote.contains("| @친구1 ") && withFriend.shareNote.contains(" readings "))
    }

    @Test func mergeAndCompress() {
        let H = Double(Self.H)
        let merged = WeeklyUsageMath.merge([s(0, 5), s(2, 9)], [WeeklySample(Int64(H), 7), WeeklySample(Int64(H) + 60_000, 6),
                                                                 WeeklySample(Int64(2 * H), 9), WeeklySample(Int64(3 * H), 1)])
        #expect(merged.map(\.percent) == [5, 7, 9, 1], "a small close dip is noise, a real drop is a reset")
        var run: [WeeklySample] = []
        for value in [3, 3, 3, 3, 4, 4, 4] { WeeklyUsageMath.addCompressed(&run, WeeklySample(Int64(run.count * 100 + value), value)) }
        #expect(run.map(\.percent) == [3, 3, 4, 4])
    }

    /// The usage API: asked while busy, not while idle, backs off after a refusal, off switch, kept across a restart.
    @Test func usageApiReadings() {
        let root = WeeklyFixture.folder("claude-api")
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        WeeklyFixture.write(history([sample(3, 9), sample(0.84, 9)]), historyFile)
        let log = root.appendingPathComponent("projects/p/s.jsonl")
        WeeklyFixture.write("", log)
        let store = root.appendingPathComponent("weekly-usage.json")
        let liveReset = now.addingTimeInterval(3 * 86400).milliseconds
        var answers = [UsageApiResult(10, "정상"), UsageApiResult(12, "정상", resetMs: liveReset), UsageApiResult(nil, "사용량 조회 거절 (HTTP 401)", retryLater: true)]
        var calls = 0
        let live = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("projects"), store: store,
                                      api: { _ in calls += 1; return answers.removeFirst() })
        live.update(now.addingTimeInterval(-30 * 60))
        #expect(calls == 1 && live.lastWindows.last?.account == 10 && live.lastWindows.last?.thisPc == 0 && live.apiStatus == "정상")
        #expect(live.resetLine == nil && live.footer == live.line, "no reset line until the service reported one")
        live.update(now.addingTimeInterval(-29 * 60))
        #expect(calls == 1, "an idle Mac is not asked again a minute later")
        WeeklyFixture.append(Self.assistant("y1", 10 * 3600 - 60, 1, 0, 0, 500) + "\n", log)
        live.update(now)
        #expect(calls == 2 && live.lastWindows.last?.account == 12 && live.lastWindows.last?.thisPc == 2 && live.lastWindows.last?.tokens == 501,
                "activity resumes, it is asked at once, and only the rise since then is this Mac's")
        live.update(now.addingTimeInterval(120))
        #expect(calls == 3 && live.apiStatus.contains("401") && live.lastWindows.last?.account == 12, "a refusal keeps the last known value")
        let reset = live.resetLine
        #expect(reset?.hasPrefix("초기화 ") == true && reset?.hasSuffix("2일 23시간 남음") == true && live.footer == (live.line ?? "") + "\n" + (reset ?? ""))
        live.update(now.addingTimeInterval(240))
        #expect(calls == 3, "after a refusal it backs off")
        live.setApiEnabled(false)
        live.update(now.addingTimeInterval(30 * 60))
        #expect(calls == 3 && live.apiStatus.hasPrefix("꺼짐"), "switched off means no request at all")
        live.flush()
        let again = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("projects"), store: store,
                                       api: { _ in calls += 1; return UsageApiResult(12, "정상") })
        again.update(now.addingTimeInterval(31 * 60))
        #expect(calls == 3 && !again.apiEnabled && again.apiSamplesNow.count == 2 && again.lastWindows.last?.thisPc == 2,
                "readings and the off switch survive a restart")
        #expect(again.resetLine?.hasPrefix("초기화 ") == true && again.resetLine?.contains("추정") == false)
    }

    /// The stale line (no login, no reading for 50 minutes), the login line in the login's last days, a failure with a
    /// fresh reading saying nothing.
    @Test func staleAndLoginLines() {
        let root = WeeklyFixture.folder("claude-gone")
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        WeeklyFixture.write(history([sample(3, 9), sample(0.84, 9)]), historyFile)
        var answer = UsageApiResult(nil, ClaudeUsage.noLogin)
        let gone = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("projects"), store: nil, api: { _ in answer })
        gone.update(now)
        let lastRead = WeeklyUsageMath.parseHistory(WeeklyFixture.read(historyFile)).last!.atMs
        let stale = gone.staleLine
        #expect(stale == WeeklyLines.staleLine(last: Date(milliseconds: lastRead), status: ClaudeUsage.noLogin))
        #expect(stale?.hasSuffix(" 이후 갱신 안 됨 · 눌러서 다시 로그인") == true && gone.footer == (gone.line ?? "") + "\n" + (stale ?? ""))
        #expect(WeeklySplit.isStale(stale ?? "") && !WeeklySplit.isStale(gone.line ?? ""))
        let endsAt = now.addingTimeInterval(4 * 86400).milliseconds
        let warned = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("projects"), store: nil,
                                        api: { _ in UsageApiResult(9, "정상") }, loginEnd: { endsAt })
        warned.update(now)
        let fourDaysLeft = warned.staleLine
        warned.update(now.addingTimeInterval(1.5 * 86400))
        #expect(fourDaysLeft == nil && warned.staleLine?.hasPrefix("로그인 2일 ") == true && WeeklySplit.isLogin(warned.staleLine ?? "")
                && !WeeklySplit.isStale(warned.staleLine ?? "") && warned.footer == (warned.line ?? "") + "\n" + (warned.staleLine ?? ""))
        answer = UsageApiResult(11, "정상")
        gone.update(now.addingTimeInterval(16 * 60))
        #expect(gone.staleLine == nil && gone.lastWindows.last?.account == 11 && gone.footer == gone.line, "the line goes once a reading comes in")
        let offline = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("projects"), store: nil,
                                         api: { _ in UsageApiResult(nil, "사용량 조회 실패 · 네트워크") })
        WeeklyFixture.write(history([sample(3, 9), sample(0.1, 9)]), historyFile)
        offline.update(now)
        #expect(offline.staleLine == nil, "a failure with a reading 6 minutes old says nothing yet")
    }

    /// Mac only: the Mac's own reader hands the API's readings in, with their own time, instead of the monitor asking.
    @Test func readingsHandedIn() {
        let root = WeeklyFixture.folder("claude-fed")
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        WeeklyFixture.write(history([sample(3, 9), sample(0.84, 9)]), historyFile)
        let fed = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("projects"), store: nil, apiFed: true)
        fed.notePresence(now.addingTimeInterval(-60))
        fed.note(UsageApiResult(12, "정상", resetMs: now.addingTimeInterval(86400).milliseconds), at: now)
        fed.update(now)
        #expect(fed.lastWindows.last?.account == 12 && fed.lastWindows.last?.thisPc == 3 && fed.resetLine?.hasPrefix("초기화 ") == true)
        fed.note(UsageApiResult(nil, ClaudeUsage.expired), at: now.addingTimeInterval(11 * 60))
        fed.update(now.addingTimeInterval(11 * 60))
        #expect(fed.staleLine?.hasSuffix("눌러서 다시 로그인") == true, "a failing feed makes the week stale like a failing request")
    }

    @Test func symlinkedProjectsRootIsScanned() throws {
        let root = WeeklyFixture.folder("claude-symlink")
        defer { try? FileManager.default.removeItem(at: root) }
        let realProjects = root.appendingPathComponent("backing/projects", isDirectory: true)
        let linkedProjects = root.appendingPathComponent("home/projects", isDirectory: true)
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        try FileManager.default.createDirectory(at: realProjects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linkedProjects.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedProjects, withDestinationURL: realProjects)

        WeeklyFixture.write(history([sample(10, 3), sample(1, 9)]), historyFile)
        let log = realProjects.appendingPathComponent("p/s.jsonl")
        WeeklyFixture.write(Self.assistant("s1", 10 * 3600 - 2 * 3600, 1, 0, 0, 200) + "\n", log)

        let tail = LogTail(mark: "\"usage\"")
        var lines: [String] = []
        tail.scan(roots: [linkedProjects], since: .distantPast, forgetQuiet: false) { lines.append($0) }
        #expect(lines.count == 1, "LogTail scans through symlinked directory roots")

        let monitor = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: linkedProjects, store: nil)
        monitor.update(now)
        #expect(monitor.lastWindows.last?.thisPc == 6 && monitor.lastWindows.last?.tokens == 201)

        // Also verify ClaudeSessionIndex.entries() enumerates symlinked session roots.
        let realSessions = root.appendingPathComponent("backing/claude-code-sessions/org/user", isDirectory: true)
        let linkedSessions = root.appendingPathComponent("home/claude-code-sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: realSessions, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedSessions, withDestinationURL: root.appendingPathComponent("backing/claude-code-sessions", isDirectory: true))
        let sid = "11111111-2222-3333-4444-555555555555"
        WeeklyFixture.write(WeeklyFixture.json(["cliSessionId": sid, "title": "Symlink Chat", "isArchived": false]),
                            realSessions.appendingPathComponent("local_1.json"))
        let index = ClaudeSessionIndex(sessionRoots: [linkedSessions], projectsRoot: linkedProjects)
        #expect(index.entries().map(\.cliSessionID) == [sid])
    }

    @Test func sharedWeightsSplitWithOtherPeopleAndMergedDevices() {
        let root = WeeklyFixture.folder("claude-shared-weights")
        defer { try? FileManager.default.removeItem(at: root) }
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        WeeklyFixture.write(history([sample(10, 3), sample(5, 3), sample(1, 9)]), historyFile)
        let shareDir = root.appendingPathComponent("share")
        let m = now.addingTimeInterval(-3 * 3600).milliseconds / 60_000

        // Case 1: This Mac is idle, my LAPTOP (weight 100) and @친구1 (weight 200) share a 6% rise → LAPTOP 2%, @친구1 4%.
        WeeklyFixture.write(WeeklyFixture.json(["device": "LAPTOP", "minutes": [[m, m + 1]], "weights": [[m, 100]]]),
                            shareDir.appendingPathComponent("LAPTOP.claude.json"))
        WeeklyFixture.write(WeeklyFixture.json(["device": "FRIEND", "minutes": [[m, m + 1]], "weights": [[m, 200]]]),
                            shareDir.appendingPathComponent("FRIEND.claude.json"))
        let drive = DriveShare(folder: shareDir, device: "PC1")
        drive.setOwner("FRIEND", "친구1")
        let monitor = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("empty-projects"),
                                         store: nil, share: { drive })
        monitor.update(now)
        #expect(monitor.lastWindows.last?.thisPc == 2 && monitor.lastWindows.last?.thisPcOnly == 0 && monitor.lastWindows.last?.people == [4])
        #expect(monitor.line?.hasSuffix("~ · PC1 0% · LAPTOP 2% · @친구1 4% · 다른 곳 3% · 계정 9%") == true)

        // Case 2: This Mac (weight 100) + LAPTOP (weight 100) + @친구1 (weight 200) over an 8% rise → PC1 2%, LAPTOP 2%, @친구1 4%.
        let history8 = root.appendingPathComponent("plan-usage-history-8.json")
        WeeklyFixture.write(history([sample(5, 0), sample(1, 8)]), history8)
        let projects = root.appendingPathComponent("projects")
        WeeklyFixture.write(Self.assistant("w1", 10 * 3600 - 3 * 3600, 100, 0, 0, 0) + "\n", projects.appendingPathComponent("p/s.jsonl"))
        let bothMonitor = WeeklyUsageMonitor(historyFiles: { [history8] }, projects: projects, store: nil, share: { drive })
        bothMonitor.update(now)
        #expect(bothMonitor.lastWindows.last?.thisPc == 4 && bothMonitor.lastWindows.last?.thisPcOnly == 2 && bothMonitor.lastWindows.last?.people == [4])
        #expect(bothMonitor.line?.hasSuffix("~ · PC1 2% · LAPTOP 2% · @친구1 4% · 다른 곳 0% · 계정 8%") == true)

        // Case 3: OLD_PC merged into PC1 (weight 100) + LAPTOP (weight 200) over a 6% rise → PC1 2%, LAPTOP 4%.
        let mergedDir = root.appendingPathComponent("share-merged")
        WeeklyFixture.write(WeeklyFixture.json(["device": "OLD_PC", "minutes": [[m, m + 1]], "weights": [[m, 100]]]),
                            mergedDir.appendingPathComponent("OLD_PC.claude.json"))
        WeeklyFixture.write(WeeklyFixture.json(["device": "LAPTOP", "minutes": [[m, m + 1]], "weights": [[m, 200]]]),
                            mergedDir.appendingPathComponent("LAPTOP.claude.json"))
        let mergedDrive = DriveShare(folder: mergedDir, device: "PC1")
        mergedDrive.merge("OLD_PC", into: "PC1")
        let mergedMonitor = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: root.appendingPathComponent("empty-projects"),
                                               store: nil, share: { mergedDrive })
        mergedMonitor.update(now)
        #expect(mergedMonitor.lastWindows.last?.thisPc == 6 && mergedMonitor.lastWindows.last?.thisPcOnly == 2)
        #expect(mergedMonitor.line?.hasSuffix("~ · PC1 2% · LAPTOP 4% · 다른 곳 3% · 계정 9%") == true)
    }

    @Test func emptyOwnSamplesClearExistingDriveFileWithoutWritingFromScratch() throws {
        let root = WeeklyFixture.folder("claude-clear-drive")
        defer { try? FileManager.default.removeItem(at: root) }
        let shareDir = root.appendingPathComponent("share")
        let ownFile = shareDir.appendingPathComponent("PC1.claude.json")
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        let projects = root.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let drive = DriveShare(folder: shareDir, device: "PC1")

        // Brand-new empty state must not create an empty share file.
        let empty = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: nil, share: { drive })
        empty.update(now)
        #expect(!FileManager.default.fileExists(atPath: ownFile.path), "brand-new empty state does not create a Drive file")

        // After writing own samples, switching the mine account to one with 0 samples clears the file.
        WeeklyFixture.write(history([sample(10, 3, org: "org-old"), sample(1, 9, org: "org-old")]), historyFile)
        let book = AccountBook(path: nil)
        let oldAcct = AccountBook.key("old-user"), newAcct = AccountBook.key("new-user")
        book.note(AccountBook.claude, oldAcct, org: AccountBook.key("org-old"))
        book.observe(AccountBook.claude, oldAcct, nowMs: t(20))
        book.note(AccountBook.claude, newAcct, org: AccountBook.key("org-new"))
        let active = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: nil, share: { drive }, accounts: book)
        active.notePresence(now.addingTimeInterval(-2 * 3600))
        active.update(now)
        #expect(WeeklyFixture.read(ownFile).contains("\"readings\":[["))

        book.setMine(AccountBook.claude, newAcct)
        active.update(now.addingTimeInterval(60))
        let clearedText = WeeklyFixture.read(ownFile)
        #expect(clearedText.contains("\"minutes\":[]") && clearedText.contains("\"weights\":[]") && clearedText.contains("\"readings\":[]"),
                "reducing own samples to 0 clears the previously written Drive file")

        // Subsequent empty pass must not rewrite the file again.
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: ownFile.path)
        active.update(now.addingTimeInterval(120))
        let afterDate = (try FileManager.default.attributesOfItem(atPath: ownFile.path))[.modificationDate] as? Date
        #expect(afterDate == oldDate, "does not keep rewriting an already-cleared Drive file")

        // Fresh monitor instance after restart does NOT wipe a pre-existing Drive file without an explicit reset,
        // especially when the local projects directory is missing or inaccessible (e.g. unmounted external SSD).
        WeeklyFixture.write(WeeklyFixture.json(["device": "PC1", "minutes": [[100, 101]], "readings": [[t(1), 9]]]), ownFile)
        let missingProjects = root.appendingPathComponent("unmounted-ssd/projects")
        let unmounted = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: missingProjects, store: nil, share: { drive }, accounts: book)
        unmounted.update(now.addingTimeInterval(180))
        #expect(WeeklyFixture.read(ownFile).contains("\"readings\":[["),
                "restarting when local projects directory is missing must preserve existing Drive file")

        let lockedProjects = root.appendingPathComponent("locked-projects")
        try FileManager.default.createDirectory(at: lockedProjects, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: lockedProjects.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedProjects.path) }
        let unreadable = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: lockedProjects, store: nil, share: { drive }, accounts: book)
        unreadable.update(now.addingTimeInterval(200))
        #expect(WeeklyFixture.read(ownFile).contains("\"readings\":[["),
                "restarting when local projects directory is unreadable must preserve existing Drive file")

        let restarted = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: nil, share: { drive }, accounts: book)
        restarted.update(now.addingTimeInterval(220))
        #expect(WeeklyFixture.read(ownFile).contains("\"readings\":[["),
                "restarting with 0 own samples does not clear Drive until an explicit account reset")

        // Explicit resetForAccountSwitch clears the pre-existing Drive file once.
        restarted.resetForAccountSwitch(accountKey: nil, now: now.addingTimeInterval(240))
        restarted.update(now.addingTimeInterval(240))
        #expect(WeeklyFixture.read(ownFile).contains("\"readings\":[]"))

        // Normal expiration after writing in-process clears the Drive file when projects root is accessible.
        let expRoot = WeeklyFixture.folder("claude-expire-drive")
        defer { try? FileManager.default.removeItem(at: expRoot) }
        let expProjects = expRoot.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: expProjects, withIntermediateDirectories: true)
        let expShare = expRoot.appendingPathComponent("share")
        let expOwnFile = expShare.appendingPathComponent("PC1.claude.json")
        let expDrive = DriveShare(folder: expShare, device: "PC1")
        let expHistory = expRoot.appendingPathComponent("plan-usage-history.json")
        WeeklyFixture.write(history([sample(1, 9)]), expHistory)
        let expMonitor = WeeklyUsageMonitor(historyFiles: { [expHistory] }, projects: expProjects, store: nil, share: { expDrive })
        expMonitor.update(now)
        #expect(WeeklyFixture.read(expOwnFile).contains("\"readings\":[["))
        expMonitor.update(now.addingTimeInterval(10 * 86400))
        #expect(WeeklyFixture.read(expOwnFile).contains("\"readings\":[]"),
                "naturally expired own samples clear the previously written Drive file when scan succeeds")
    }

    @Test func accountSwitchResetsApiSamplesAndStoredWeeksWithoutMixingIntoAccountB() throws {
        let root = WeeklyFixture.folder("claude-acct-switch")
        defer { try? FileManager.default.removeItem(at: root) }
        let projects = root.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let store = root.appendingPathComponent("weekly-usage.json")
        let shareDir = root.appendingPathComponent("share")
        let ownFile = shareDir.appendingPathComponent("PC1.claude.json")
        let drive = DriveShare(folder: shareDir, device: "PC1")
        let historyFile = root.appendingPathComponent("plan-usage-history.json")

        let book = AccountBook(path: nil)
        let acctA = AccountBook.key("claude-a"), acctB = AccountBook.key("claude-b")
        book.note(AccountBook.claude, acctA, org: AccountBook.key("org-a"))
        book.observe(AccountBook.claude, acctA, nowMs: t(40))
        book.note(AccountBook.claude, acctB, org: AccountBook.key("org-b"))

        // Account A records a finished week (40% -> 46% -> 3%) and an API reading (15%).
        WeeklyFixture.write(history([sample(30, 40, org: "org-a"), sample(20, 46, org: "org-a"), sample(10, 3, org: "org-a")]), historyFile)
        let monitor = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: store, apiFed: true,
                                         share: { drive }, accounts: book)
        monitor.note(UsageApiResult(15, "정상"), at: now.addingTimeInterval(-30 * 60))
        monitor.update(now)
        monitor.flush(now)
        #expect(monitor.apiSamplesNow.count == 1 && monitor.lastWindows.count == 2)
        #expect(WeeklyFixture.read(store).contains("\"accountKey\":\"\(acctA)\""))
        #expect(WeeklyFixture.read(ownFile).contains(",15]"))

        // Calling resetForAccountSwitch with the SAME account key is a no-op and preserves samples.
        monitor.resetForAccountSwitch(accountKey: acctA, now: now.addingTimeInterval(10))
        #expect(monitor.apiSamplesNow.count == 1)

        // Switching to account B resets apiSamples, storedWeeks, sharedReadings, and persists accountKey B.
        book.setMine(AccountBook.claude, acctB)
        monitor.resetForAccountSwitch(accountKey: acctB, now: now.addingTimeInterval(60))
        #expect(monitor.apiSamplesNow.isEmpty && monitor.lastWindows.isEmpty && monitor.current == nil)
        let savedAfterReset = WeeklyFixture.read(store)
        #expect(savedAfterReset.contains("\"accountKey\":\"\(acctB)\""))
        #expect(savedAfterReset.contains("\"apiSamples\":[]") && savedAfterReset.contains("\"weeks\":[]"))

        // Updating under account B with B's own 4% sample must NOT include A's 15% API reading or A's finished week.
        WeeklyFixture.write(history([sample(30, 40, org: "org-a"), sample(1, 4, org: "org-b")]), historyFile)
        monitor.update(now.addingTimeInterval(120))
        #expect(monitor.lastWindows.count == 1 && monitor.lastWindows.last?.account == 4)
        #expect(!WeeklyFixture.read(ownFile).contains(",15]"), "account A apiSample must not leak into account B Drive file")

        // Across a restart: if weekly-usage.json holds account A's key and apiSamples while AccountBook switched to B,
        // update() detects the mismatch and drops A's state before computing or sharing.
        let store2 = root.appendingPathComponent("weekly-usage-restart.json")
        let monA = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: store2, apiFed: true)
        monA.note(UsageApiResult(88, "정상"), at: now.addingTimeInterval(-20 * 60))
        monA.resetForAccountSwitch(accountKey: acctA, now: now)
        monA.note(UsageApiResult(88, "정상"), at: now.addingTimeInterval(-10 * 60))
        monA.flush(now)
        #expect(WeeklyFixture.read(store2).contains("\"accountKey\":\"\(acctA)\"") && WeeklyFixture.read(store2).contains(",88]"))

        let monB = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: store2, apiFed: true,
                                      share: { drive }, accounts: book)
        monB.update(now.addingTimeInterval(180))
        #expect(monB.apiSamplesNow.isEmpty && monB.lastWindows.last?.account == 4)
        #expect(WeeklyFixture.read(store2).contains("\"accountKey\":\"\(acctB)\"") && !WeeklyFixture.read(store2).contains(",88]"))
    }

    @Test func roundedPartsNeverExceedWindowTotal() {
        let H = Double(Self.H)
        // B7 counterexample: 0 -> 3% split evenly (1.5% + 1.5%) would naively round to 2 + 2 = 4 > 3.
        let halfAndHalf = WeeklyUsageMath.windows(
            [s(0, 0), s(1, 3)],
            [WeeklyActivity(Int64(0.5 * H), 100, weight: 100)],
            people: [WeeklyParty(seen: [Int64(0.5 * H)], weights: [(Int64(0.5 * H), 100)])]
        )
        #expect(halfAndHalf.count == 1)
        #expect(halfAndHalf[0].account == 3 && halfAndHalf[0].thisPc == 2 && halfAndHalf[0].people == [1])
        #expect(halfAndHalf[0].thisPc + (halfAndHalf[0].people?.reduce(0, +) ?? 0) <= halfAndHalf[0].account)

        // Two unweighted people splitting 0 -> 3% evenly while this PC is idle: 0 + 1.5 + 1.5 -> 0, [2, 1].
        let twoPeople = WeeklyUsageMath.windows(
            [s(0, 0), s(1, 3)],
            [],
            people: [
                WeeklyParty(seen: [Int64(0.5 * H)], weights: []),
                WeeklyParty(seen: [Int64(0.6 * H)], weights: []),
            ]
        )
        #expect(twoPeople[0].thisPc == 0 && twoPeople[0].people == [2, 1])

        // Exact integer credit (2.0) must not be decremented when two others caused the rounding overflow (1.5 + 1.5).
        let exactPlusHalves = WeeklyUsageMath.windows(
            [s(0, 0), s(1, 2), s(2, 5)],
            [WeeklyActivity(Int64(0.5 * H), 100, weight: 100)],
            people: [
                WeeklyParty(seen: [Int64(1.5 * H)], weights: []),
                WeeklyParty(seen: [Int64(1.6 * H)], weights: []),
            ]
        )
        #expect(exactPlusHalves[0].account == 5 && exactPlusHalves[0].thisPc == 2 && exactPlusHalves[0].people == [2, 1])

        // Three weighted sides (16 : 15 : 9) over 0 -> 4% -> raw [1.6, 1.5, 0.9] -> smallest frac (1.5) decremented -> [2, 1, 1].
        let weightedThree = WeeklyUsageMath.windows(
            [s(0, 0), s(1, 4)],
            [WeeklyActivity(Int64(0.5 * H), 100, weight: 160)],
            people: [
                WeeklyParty(seen: [Int64(0.5 * H)], weights: [(Int64(0.5 * H), 150)]),
                WeeklyParty(seen: [Int64(0.5 * H)], weights: [(Int64(0.5 * H), 90)]),
            ]
        )
        #expect(weightedThree[0].thisPc == 2 && weightedThree[0].people == [1, 1])

        // Finished week before a reset also enforces thisPc + sum(people) <= account.
        let withReset = WeeklyUsageMath.windows(
            [s(0, 0), s(1, 3), s(2, 1)],
            [WeeklyActivity(Int64(0.5 * H), 100, weight: 100)],
            people: [WeeklyParty(seen: [Int64(0.5 * H)], weights: [(Int64(0.5 * H), 100)])]
        )
        #expect(withReset.count == 2 && withReset[0].thisPc == 2 && withReset[0].people == [1])
    }

    @Test func mergePreservesZeroPercentResetWithinTenMinutes() {
        let t0: Int64 = 1_800_000_000_000
        // 1% → 0% and 2% → 0% within 10 minutes are real weekly resets, not rounding noise.
        let resetFrom1 = WeeklyUsageMath.merge([WeeklySample(t0, 1)], [WeeklySample(t0 + 2 * 60_000, 0)])
        #expect(resetFrom1.map(\.percent) == [1, 0])
        let resetFrom2 = WeeklyUsageMath.merge([WeeklySample(t0, 2)], [WeeklySample(t0 + 5 * 60_000, 0), WeeklySample(t0 + 20 * 60_000, 3)])
        #expect(resetFrom2.map(\.percent) == [2, 0, 3])
        let windows = WeeklyUsageMath.windows(resetFrom2, [])
        #expect(windows.count == 2 && windows[0].account == 2 && windows[1].account == 3)

        // Small non-zero dips within 10 minutes remain filtered as rounding noise.
        let noise50 = WeeklyUsageMath.merge([WeeklySample(t0, 50)], [WeeklySample(t0 + 2 * 60_000, 49)])
        #expect(noise50.map(\.percent) == [50])
        let noise2 = WeeklyUsageMath.merge([WeeklySample(t0, 2)], [WeeklySample(t0 + 2 * 60_000, 1)])
        #expect(noise2.map(\.percent) == [2])
    }

    @Test func logTailScansNestedSymlinkDirsAndFilesWithoutLoops() throws {
        let root = WeeklyFixture.folder("logtail-symlinks")
        defer { try? FileManager.default.removeItem(at: root) }
        let scanRoot = root.appendingPathComponent("scan", isDirectory: true)
        let externalDir = root.appendingPathComponent("external-dir", isDirectory: true)
        let externalFile = root.appendingPathComponent("external-single.jsonl")
        try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        WeeklyFixture.write(Self.assistant("nested-1", 60, 10, 0, 0, 5) + "\n", externalDir.appendingPathComponent("nested.jsonl"))
        WeeklyFixture.write(Self.assistant("single-1", 120, 20, 0, 0, 5) + "\n", externalFile)

        // Nested symlinked directory, symlinked .jsonl file, cyclic symlink back to root, and dangling symlink.
        try FileManager.default.createSymbolicLink(at: scanRoot.appendingPathComponent("linked-dir"), withDestinationURL: externalDir)
        try FileManager.default.createSymbolicLink(at: scanRoot.appendingPathComponent("linked-file.jsonl"), withDestinationURL: externalFile)
        try FileManager.default.createSymbolicLink(at: externalDir.appendingPathComponent("cycle"), withDestinationURL: scanRoot)
        try FileManager.default.createSymbolicLink(atPath: scanRoot.appendingPathComponent("dangling.jsonl").path,
                                                   withDestinationPath: "/nonexistent/logtail-target.jsonl")

        let tail = LogTail(mark: "\"usage\"")
        var lines: [String] = []
        tail.scan(roots: [scanRoot], since: .distantPast, forgetQuiet: false) { lines.append($0) }
        #expect(lines.count == 2)
        #expect(lines.contains { $0.contains("\"nested-1\"") } && lines.contains { $0.contains("\"single-1\"") })

        // Appending to the symlinked .jsonl target is picked up on the next scan without re-reading old lines.
        WeeklyFixture.append(Self.assistant("single-2", 180, 30, 0, 0, 5) + "\n", externalFile)
        var secondPass: [String] = []
        tail.scan(roots: [scanRoot], since: .distantPast, forgetQuiet: false) { secondPass.append($0) }
        #expect(secondPass.count == 1 && secondPass[0].contains("\"single-2\""))
    }

    @Test func logTailEnumeratesSortedExactExtensionAndSkipsUnchangedReopen() throws {
        let root = WeeklyFixture.folder("logtail-stamp-skip")
        defer { try? FileManager.default.removeItem(at: root) }
        let scanRoot = root.appendingPathComponent("scan", isDirectory: true)
        let subA = scanRoot.appendingPathComponent("a-dir", isDirectory: true)
        let subB = scanRoot.appendingPathComponent("b-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)

        // Exact pathExtension edge cases: ".jsonl", "..jsonl", "upper.JSONL", "noise.txt" excluded; ".hidden.jsonl" included.
        WeeklyFixture.write("{\"usage\":0}\n", scanRoot.appendingPathComponent(".jsonl"))
        WeeklyFixture.write("{\"usage\":0}\n", scanRoot.appendingPathComponent("..jsonl"))
        WeeklyFixture.write("{\"usage\":0}\n", scanRoot.appendingPathComponent("upper.JSONL"))
        WeeklyFixture.write("{\"usage\":0}\n", scanRoot.appendingPathComponent("noise.txt"))
        WeeklyFixture.write("{\"usage\":1}\n", scanRoot.appendingPathComponent(".hidden.jsonl"))
        let fileB = subB.appendingPathComponent("z.jsonl")
        let fileA = subA.appendingPathComponent("m.jsonl")
        WeeklyFixture.write("{\"usage\":\"A001\"}\n", fileA)
        WeeklyFixture.write("{\"usage\":\"B001\"}\n", fileB)

        let listed = try #require(LogTail.jsonlFilesChecked(under: scanRoot.path))
        let names = listed.map(\.lastPathComponent)
        #expect(names == [".hidden.jsonl", "m.jsonl", "z.jsonl"], "must match NSString.pathExtension == jsonl in sorted DFS order")

        // Verify scan skips FileHandle reopen when size + mtime are unchanged.
        let tail = LogTail(mark: "\"usage\"")
        var seen: [String] = []
        tail.scan(roots: [subA], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen == ["{\"usage\":\"A001\"}"])
        #expect(tail.readOpenCount == 1)

        seen.removeAll()
        tail.scan(roots: [subA], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen.isEmpty)
        #expect(tail.readOpenCount == 1, "identical size and mtime must skip FileHandle open/seekToEnd")

        // Same byte length, different mtime -> must reopen and re-read updated content.
        let sameLenLine = "{\"usage\":\"A002\"}\n"
        #expect(sameLenLine.utf8.count == "{\"usage\":\"A001\"}\n".utf8.count)
        try Data(sameLenLine.utf8).write(to: fileA)
        let bumped = Date().addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: bumped], ofItemAtPath: fileA.path)
        seen.removeAll()
        tail.scan(roots: [subA], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen == ["{\"usage\":\"A002\"}"])
        #expect(tail.readOpenCount == 2)

        // Append -> reads only the appended line.
        WeeklyFixture.append("{\"usage\":\"A003\"}\n", fileA)
        seen.removeAll()
        tail.scan(roots: [subA], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen == ["{\"usage\":\"A003\"}"])
        #expect(tail.readOpenCount == 3)

        // Truncate -> resets offset to 0 and re-reads from start.
        try Data("{\"usage\":\"T1\"}\n".utf8).write(to: fileA)
        seen.removeAll()
        tail.scan(roots: [subA], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen == ["{\"usage\":\"T1\"}"])
        #expect(tail.readOpenCount == 4)

        // forgetQuiet drops quiet files from both offsets and lastScannedStamp.
        tail.scan(roots: [subA], since: Date().addingTimeInterval(600), forgetQuiet: true) { _ in }
        #expect(tail.offsets.isEmpty)
        seen.removeAll()
        tail.scan(roots: [subA], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen == ["{\"usage\":\"T1\"}"])
        #expect(tail.readOpenCount == 5)
    }

    @Test func logTailDetectsInodeReplacementWithSameSizeMtimeAndLongerFile() throws {
        let root = WeeklyFixture.folder("logtail-inode-replace")
        defer { try? FileManager.default.removeItem(at: root) }
        let scanDir = root.appendingPathComponent("scan", isDirectory: true)
        let stagingDir = root.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: scanDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let target = scanDir.appendingPathComponent("session.jsonl")
        let fixedMtime = Date(timeIntervalSince1970: 1_800_000_000)

        let line1 = "{\"usage\":\"R001\"}\n"
        try Data(line1.utf8).write(to: target)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: target.path)

        let tail = LogTail(mark: "\"usage\"")
        var seen: [String] = []
        tail.scan(roots: [scanDir], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen == ["{\"usage\":\"R001\"}"])
        #expect(tail.readOpenCount == 1)

        // (a) Replace with a different inode that has the EXACT same byte size and EXACT same mtime.
        let replacementSame = stagingDir.appendingPathComponent("same.jsonl")
        let line2 = "{\"usage\":\"R002\"}\n"
        #expect(line1.utf8.count == line2.utf8.count)
        try Data(line2.utf8).write(to: replacementSame)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: replacementSame.path)
        #expect(rename(replacementSame.path, target.path) == 0)

        seen.removeAll()
        tail.scan(roots: [scanDir], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen == ["{\"usage\":\"R002\"}"], "inode replacement with identical size and mtime must reset offset to 0")
        #expect(tail.readOpenCount == 2)

        // (b) Replace with a LONGER file on a different inode: must reread from byte 0 (including prefix before old offset).
        let replacementLonger = stagingDir.appendingPathComponent("longer.jsonl")
        let longerContent = "{\"usage\":\"L001\"}\n{\"usage\":\"L002\"}\n"
        #expect(longerContent.utf8.count > line2.utf8.count)
        try Data(longerContent.utf8).write(to: replacementLonger)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: replacementLonger.path)
        #expect(rename(replacementLonger.path, target.path) == 0)

        seen.removeAll()
        tail.scan(roots: [scanDir], since: .distantPast, forgetQuiet: false) { seen.append($0) }
        #expect(seen == ["{\"usage\":\"L001\"}", "{\"usage\":\"L002\"}"],
                "replacing with a longer file on a new inode must reread from byte 0")
        #expect(tail.readOpenCount == 3)
    }

    @Test func appDirentHasExactJsonlExtensionMatchesFoundationNSString() throws {
        let cases = [
            ".jsonl",
            "..jsonl",
            "...jsonl",
            "....jsonl",
            ".....jsonl",
            "a.jsonl",
            ".a.jsonl",
            "..a.jsonl",
            "a..jsonl",
            "a.JSONL",
            " .jsonl",
            "가.jsonl",
            "a.jsonl.",
            "jsonl",
        ]
        for name in cases {
            let expected = (name as NSString).pathExtension == "jsonl"
            let fromString = AppDirent.hasExactJsonlExtension(name)
            let fromPointer = name.withCString { ptr in
                AppDirent.hasExactJsonlExtension(ptr, len: name.utf8.count)
            }
            #expect(fromString == expected, "String overload mismatch for \(name.debugDescription)")
            #expect(fromPointer == expected, "UnsafePointer overload mismatch for \(name.debugDescription)")
        }

        // Verify directory enumeration via LogTail agrees with Foundation on dot-prefixed filenames.
        let root = WeeklyFixture.folder("logtail-dots-ext")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in [".jsonl", "..jsonl", "...jsonl", "....jsonl", ".....jsonl", "a.jsonl", ".a.jsonl", "a.JSONL"] {
            WeeklyFixture.write("{\"usage\":1}\n", root.appendingPathComponent(name))
        }
        let listed = try #require(LogTail.jsonlFilesChecked(under: root.path)).map(\.lastPathComponent)
        #expect(listed == [".....jsonl", "....jsonl", ".a.jsonl", "a.jsonl"])
    }

    @Test func flushBeforeFirstUpdateMergesPreloadPresenceAndApiSamplesWithDiskStore() throws {
        let root = WeeklyFixture.folder("b3-preload-flush")
        defer { try? FileManager.default.removeItem(at: root) }
        let claudeStore = root.appendingPathComponent("weekly-usage.json")
        let codexStore = root.appendingPathComponent("codex-weekly.json")
        let projects = root.appendingPathComponent("projects", isDirectory: true)
        let sessions = root.appendingPathComponent("sessions", isDirectory: true)
        let historyFile = root.appendingPathComponent("plan-usage-history.json")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)

        // Seed existing disk store for WeeklyUsageMonitor via an initial monitor session.
        let t1 = now.addingTimeInterval(-3600)
        let t2 = now.addingTimeInterval(-1800)
        let t3 = now.addingTimeInterval(-600)
        let seedClaude = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: claudeStore, apiFed: true)
        seedClaude.notePresence(t1)
        seedClaude.note(UsageApiResult(10, "정상", resetMs: now.addingTimeInterval(3 * 86400).milliseconds), at: t1)
        seedClaude.update(now)
        seedClaude.flush(now)

        // New instance quits during the 3.5 s startup delay (before first update()): notePresence + note + flush must merge, not drop or overwrite disk.
        let earlyClaude = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: claudeStore, apiFed: true)
        earlyClaude.notePresence(t2)
        earlyClaude.note(UsageApiResult(14, "정상"), at: t3)
        earlyClaude.flush(now)

        let verifyClaude = WeeklyUsageMonitor(historyFiles: { [historyFile] }, projects: projects, store: claudeStore, apiFed: true)
        verifyClaude.update(now)
        #expect(verifyClaude.apiSamplesNow.map(\.percent) == [10, 14], "Early pre-update API sample must merge with disk samples")
        let claudeSaved = try #require(ShareFiles.json(claudeStore.path))
        let presenceMinutes = DriveShare.rows(claudeSaved, "presence").flatMap { Array($0[0]...$0[1]) }
        #expect(presenceMinutes.contains(t1.milliseconds / 60_000) && presenceMinutes.contains(t2.milliseconds / 60_000),
                "Early pre-update presence minute must merge with existing disk presence")

        // Same scenario for CodexWeeklyMonitor: seed disk store, then note() + flush() before first update().
        let resetMs = now.addingTimeInterval(4 * 86400).milliseconds
        let seedCodex = CodexWeeklyMonitor(roots: [sessions], store: codexStore)
        seedCodex.note(UsageApiResult(20, "정상", resetMs: resetMs), at: t1)
        seedCodex.update(now)
        seedCodex.flush(now)

        let earlyCodex = CodexWeeklyMonitor(roots: [sessions], store: codexStore)
        earlyCodex.note(UsageApiResult(25, "정상", resetMs: resetMs), at: t3)
        earlyCodex.flush(now)

        let verifyCodex = CodexWeeklyMonitor(roots: [sessions], store: codexStore)
        verifyCodex.update(now)
        #expect(verifyCodex.apiSamplesNow.map(\.percent) == [20, 25], "Early pre-update Codex API sample must merge with disk samples")
    }
}
