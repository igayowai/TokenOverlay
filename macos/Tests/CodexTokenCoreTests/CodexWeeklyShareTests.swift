import Foundation
import Testing
@testable import CodexTokenCore

/// Ported from TurnChecks.cs (Windows): the Codex week split by device, the Drive share's files and group, the link
/// that looks for Google Drive, the device ID and the device manager's wording.
@Suite struct CodexWeeklySplitChecks {
    static let M: Int64 = 60_000
    let weekNow = Date(milliseconds: 1_000 * M)
    var resetB: Int64 { weekNow.milliseconds + 3 * 24 * 60 * Self.M }
    var M: Int64 { Self.M }
    func c(_ at: Int64, _ percent: Int, _ reset: Int64, local: Bool = true, person: Int = 0, weight: Double = 0) -> CodexWeeklySample {
        CodexWeeklySample(at * Self.M, percent, reset, local: local, person: person, weight: weight)
    }

    @Test func weekMath() throws {
        let resetA: Int64 = 500 * M
        let week = try #require(CodexWeeklyMath.week([
            c(400, 70, resetA),           // last week: left out
            c(600, 1, resetB),            // first reading of the week, after a long pause: elsewhere
            c(605, 2, resetB),            // busy: this PC +1
            c(610, 3, resetB + 1_000),    // same reset reported a second off: still this week, +1
            c(700, 13, resetB),           // after 90 quiet minutes: elsewhere +10
            c(702, 12, resetB),           // a dip is noise
            c(704, 14, resetB)], now: weekNow))
        #expect(week.account == 14 && week.thisPc == 3 && week.startMs == resetB - 7 * 24 * 60 * M)
        #expect(CodexWeeklyMath.week([c(600, 5, weekNow.milliseconds - M)], now: weekNow) == nil, "a week whose reset has passed shows nothing")
        #expect(CodexWeeklyMath.line(week).contains("· 나 3% · 다른 곳 11% · 계정 14%"))
        let parsed = CodexWeeklyMath.parseLine(#"{"timestamp":"2026-10-16T09:55:15.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":33.0,"window_minutes":10080,"resets_at":1792649651},"secondary":null}}}"#)
        #expect(parsed?.percent == 33 && parsed?.resetMs == 1_792_649_651_000)
        #expect(CodexWeeklyMath.parseLine(#"{"timestamp":"2026-10-16T09:55:15.000Z","payload":{"rate_limits":{"limit_id":"base_model_inference","primary":{"used_percent":3.0,"window_minutes":10080,"resets_at":1}}}}"#) == nil)
    }

    @Test func peopleAskedReadingsDropsAndSpend() throws {
        let withPeople = try #require(CodexWeeklyMath.week([c(600, 10, resetB), c(601, 12, resetB), c(610, 12, resetB, person: 1), c(611, 15, resetB, person: 1)],
                                                           now: weekNow, people: 1))
        #expect(withPeople.account == 15 && withPeople.thisPc == 2 && withPeople.people == [3])
        #expect(CodexWeeklyMath.line(withPeople, people: ["친구1"]).contains("· 나 2% · @친구1 3% · 다른 곳 10% · 계정 15%"))
        // Asked readings (not requests) in between: a rise while no request was logged is elsewhere even when close.
        let asked = try #require(CodexWeeklyMath.week([c(600, 10, resetB), c(610, 10, resetB, local: false), c(620, 13, resetB, local: false),
                                                       c(625, 13, resetB), c(626, 15, resetB, local: false), c(630, 15, resetB, local: false),
                                                       c(640, 16, resetB, local: false)], now: weekNow))
        #expect(asked.account == 16 && asked.thisPc == 2)
        let dropped = try #require(CodexWeeklyMath.week([c(600, 40, resetB), c(700, 2, resetB, local: false), c(701, 2, resetB), c(702, 4, resetB, local: false)],
                                                        now: weekNow))
        #expect(dropped.account == 4 && dropped.thisPc == 2 && dropped.startMs == 700 * M, "a clear drop starts a new week at that reading")
        // 2026-12-02: the laptop's first request after two quiet hours logged the 50% it last knew; this PC had read 56%.
        let staleDip = try #require(CodexWeeklyMath.week([c(600, 50, resetB), c(717, 56, resetB, local: false), c(720, 50, resetB),
                                                          c(721, 56, resetB), c(724, 57, resetB)], now: weekNow))
        let lastLow = try #require(CodexWeeklyMath.week([c(600, 40, resetB), c(700, 2, resetB, local: false)], now: weekNow))
        #expect(staleDip.account == 57 && staleDip.thisPc == 1 && staleDip.startMs == resetB - 7 * 24 * 60 * M)
        #expect(lastLow.account == 40 && lastLow.startMs == resetB - 7 * 24 * 60 * M)
        // Both of my devices busy in one stretch: this PC spent 100, the laptop 300 → 1 : 3; unknown spend → half each.
        func overlap(_ laptop: Double) -> [CodexWeeklySample] {
            [c(600, 10, resetB, weight: 0), c(601, 10, resetB, weight: 100), c(602, 10, resetB, person: 1, weight: laptop), c(603, 14, resetB, local: false)]
        }
        let split = CodexWeeklyMath.week(overlap(300), now: weekNow, people: 1, devices: 1)
        let unknown = CodexWeeklyMath.week(overlap(.nan), now: weekNow, people: 1, devices: 1)
        let person = CodexWeeklyMath.week(overlap(300), now: weekNow, people: 1)
        #expect(split?.thisPc == 1 && split?.people == [3] && unknown?.thisPc == 2 && unknown?.people == [2] && person?.thisPc == 4 && person?.people == [0])
        #expect(CodexWeeklyMath.parseLine(#"{"timestamp":"2026-12-02T13:00:00.000Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":900,"output_tokens":10,"total_tokens":1010}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":5.0,"window_minutes":10080,"resets_at":1792649651}}}}"#)?.weight == 270)
        #expect(CodexWeeklyMath.parseLine(#"{"timestamp":"2026-12-02T13:00:00.000Z","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":5.0,"window_minutes":10080,"resets_at":1792649651}}}}"#)?.weight == 0)
    }

    // MARK: the monitor with the share

    let realNow = Date()
    var resetSeconds: Int64 { realNow.addingTimeInterval(3 * 86400).milliseconds / 1000 }
    func reading(_ at: Date, _ percent: Int, input: Int? = nil) -> String {
        var payload: [String: Any] = ["type": "token_count", "rate_limits": ["limit_id": "codex",
            "primary": ["used_percent": Double(percent), "window_minutes": 10080, "resets_at": resetSeconds]]]
        if let input { payload["info"] = ["last_token_usage": ["input_tokens": input, "cached_input_tokens": 0, "output_tokens": 0]] }
        return WeeklyFixture.json(["timestamp": WeeklyFixture.iso(at), "type": "event_msg", "payload": payload])
    }

    @Test func monitorWithTheShare() {
        let root = WeeklyFixture.folder("codex-share")
        let logs = root.appendingPathComponent("sessions"), shareDir = root.appendingPathComponent("share")
        WeeklyFixture.write(reading(realNow.addingTimeInterval(-3600), 10) + "\n" + reading(realNow.addingTimeInterval(-58 * 60), 11) + "\n",
                            logs.appendingPathComponent("rollout-weekly.jsonl"))
        let laptopAt = realNow.addingTimeInterval(-30 * 60).milliseconds
        WeeklyFixture.write(WeeklyFixture.json(["device": "LAPTOP", "samples": [[laptopAt, 15, resetSeconds * 1000], [laptopAt + 2 * M, 16, resetSeconds * 1000]]]),
                            shareDir.appendingPathComponent("LAPTOP.codex.json"))
        let alone = CodexWeeklyMonitor(roots: [logs])
        alone.update(realNow)
        let drive = DriveShare(folder: shareDir, device: "PC1")
        let together = CodexWeeklyMonitor(roots: [logs], share: { drive })
        together.update(realNow)
        #expect(alone.footer?.hasPrefix("이번주 ") == true && alone.footer?.contains("· 나 1% · 다른 곳 10% · 계정 11%") == true)
        #expect(together.footer?.contains("· PC1 1% · LAPTOP 1% · 다른 곳 14% · 계정 16%") == true)
        #expect(WeeklyFixture.read(shareDir.appendingPathComponent("PC1.codex.json")).contains("\"samples\":[["))
        WeeklyFixture.write(WeeklyFixture.json(["device": "BROKEN", "name": "A\nVERY-LONG-NAME-" + String(repeating: "x", count: 80),
                                                "samples": [[laptopAt + M, 900, resetSeconds * 1000], [laptopAt + 3 * M, 50, laptopAt - M]]]),
                            shareDir.appendingPathComponent("BROKEN.codex.json"))
        let guarded = CodexWeeklyMonitor(roots: [logs], share: { drive })
        guarded.update(realNow)
        #expect(guarded.footer?.contains("· PC1 1% · LAPTOP 1% · 다른 곳 14% · 계정 16%") == true && guarded.footer?.contains("VERY-LONG") == false,
                "impossible readings are skipped")
        #expect(DriveShare.shownName("A\nVERY-LONG-NAME-" + String(repeating: "x", count: 80))?.count == 40)
        #expect(DriveShare.isPlainId("pc-7a01b2c3") && !DriveShare.isPlainId(#"..\..\x"#) && !DriveShare.isPlainId("a/b") && !DriveShare.isPlainId(".."))
        try? FileManager.default.removeItem(at: shareDir.appendingPathComponent("BROKEN.codex.json"))

        // A second device of mine (a tablet, busy 20 min ago: 16 → 18) gets its own part, the last busy first.
        let twoShare = root.appendingPathComponent("two/devices")
        try? FileManager.default.createDirectory(at: twoShare, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: shareDir.appendingPathComponent("LAPTOP.codex.json"), to: twoShare.appendingPathComponent("LAPTOP.codex.json"))
        let tabletAt = realNow.addingTimeInterval(-20 * 60).milliseconds
        WeeklyFixture.write(WeeklyFixture.json(["device": "TABLET", "samples": [[tabletAt, 16, resetSeconds * 1000], [tabletAt + 2 * M, 18, resetSeconds * 1000]]]),
                            twoShare.appendingPathComponent("TABLET.codex.json"))
        let two = CodexWeeklyMonitor(roots: [logs], share: { DriveShare(folder: twoShare, device: "PC1") })
        two.update(realNow)
        #expect(two.footer?.contains("· PC1 1% · TABLET 2% · LAPTOP 1% · 다른 곳 14% · 계정 18%") == true)

        // Someone else sharing the folder: their device is read apart from mine and named in the status.
        let friendAt = realNow.addingTimeInterval(-10 * 60).milliseconds
        WeeklyFixture.write(WeeklyFixture.json(["device": "FRIEND", "samples": [[friendAt, 17, resetSeconds * 1000], [friendAt + 2 * M, 19, resetSeconds * 1000]]]),
                            shareDir.appendingPathComponent("FRIEND.codex.json"))
        drive.setOwner("FRIEND", "친구1")
        together.update(realNow)
        #expect(together.footer?.contains("· PC1 1% · LAPTOP 1% · @친구1 2% · 다른 곳 15% · 계정 19%") == true)
        #expect(drive.status == "연결됨 · 내 기기 2대 (PC1, LAPTOP) · 다른 사람 친구1")
        #expect(together.shareNote.contains("| @친구1 ") && together.shareNote.contains(": samples "))
    }

    @Test func spendThroughTheShare() {
        let root = WeeklyFixture.folder("codex-spend")
        let logs = root.appendingPathComponent("sessions"), shareDir = root.appendingPathComponent("devices")
        let spendAt = realNow.addingTimeInterval(-30 * 60)
        WeeklyFixture.write(reading(spendAt, 20, input: 0) + "\n" + reading(spendAt.addingTimeInterval(60), 20, input: 100) + "\n",
                            logs.appendingPathComponent("rollout-spend.jsonl"))
        let laptop = spendAt.addingTimeInterval(80).milliseconds
        WeeklyFixture.write(WeeklyFixture.json(["device": "LAPTOP", "samples": [[laptop, 20, resetSeconds * 1000], [laptop + M, 24, resetSeconds * 1000]],
                                                "tokens": [[laptop, 300]]]), shareDir.appendingPathComponent("LAPTOP.codex.json"))
        let monitor = CodexWeeklyMonitor(roots: [logs], share: { DriveShare(folder: shareDir, device: "PC1") })
        monitor.update(realNow)
        #expect(monitor.footer?.contains("· PC1 1% · LAPTOP 3% · 다른 곳 20% · 계정 24%") == true)
        let written = WeeklyFixture.read(shareDir.appendingPathComponent("PC1.codex.json"))
        #expect(written.contains("\"tokens\":[[") && written.contains(",100]]"))
    }

    @Test func askedReadingsKeptAcrossARestart() {
        let root = WeeklyFixture.folder("codex-api")
        let logs = root.appendingPathComponent("sessions")
        WeeklyFixture.write(reading(realNow.addingTimeInterval(-3600), 10) + "\n" + reading(realNow.addingTimeInterval(-58 * 60), 11) + "\n",
                            logs.appendingPathComponent("rollout-weekly.jsonl"))
        let store = root.appendingPathComponent("codex-weekly.json")
        var calls = 0
        let withApi = CodexWeeklyMonitor(roots: [logs], api: { _ in calls += 1; return UsageApiResult(17, "정상", resetMs: resetSeconds * 1000) }, store: store)
        withApi.update(realNow)
        withApi.update(realNow.addingTimeInterval(30))
        withApi.update(realNow.addingTimeInterval(11 * 60))
        withApi.flush()
        let reloaded = CodexWeeklyMonitor(roots: [logs], api: { _ in UsageApiResult(nil, "Codex 앱이 꺼져 있음") }, store: store)
        reloaded.update(realNow.addingTimeInterval(12 * 60))
        #expect(calls == 2 && reloaded.apiSamplesNow.count == 2 && reloaded.apiStatus == "Codex 앱이 꺼져 있음" && reloaded.footer?.contains("계정 17%") == true)
    }

    // MARK: the share's files and group

    @Test func deviceId() {
        let id = DeviceIdentity.fromMachineGuid("1d4e6a2c-0000-4000-8000-000000000001")
        #expect(id == DeviceIdentity.fromMachineGuid(" 1D4E6A2C-0000-4000-8000-000000000001 "))
        #expect(id != DeviceIdentity.fromMachineGuid("1d4e6a2c-0000-4000-8000-000000000002"))
        #expect(id.range(of: "^pc-[0-9a-f]{8}$", options: .regularExpression) != nil)
        // Same hash as the Windows PCs' (C#: "pc-" + SHA-256("TokenOverlay|" + id)[..8]).
        #expect(DeviceIdentity.fromMachineGuid("abc") == "pc-af8e0327")
        #expect(DeviceIdentity.id(dataFolder: WeeklyFixture.folder("id")).hasPrefix("pc-"))
    }

    @Test func filesByDeviceId() {
        let dir = WeeklyFixture.folder("names").appendingPathComponent("devices")
        WeeklyFixture.write(WeeklyFixture.json(["device": "pc-0000beef", "name": "노트북"]), dir.appendingPathComponent("pc-0000beef.codex.json"))
        let share = DriveShare(folder: dir, device: "pc-1234abcd", name: "Mac-mini")
        share.write("codex", ["device": share.device, "name": share.name])
        _ = share.readOthers("codex", now: Date())
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("pc-1234abcd.codex.json").path))
        #expect(share.status == "연결됨 · 내 기기 2대 (Mac-mini, 노트북)")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("pc-1234abcd.codex.json.tmp").path))
    }

    @Test func deviceGroup() {
        let groupRoot = WeeklyFixture.folder("group")
        let devices = groupRoot.appendingPathComponent("base/devices")
        WeeklyFixture.write(WeeklyFixture.json(["device": "pc-b", "name": "노트북"]), devices.appendingPathComponent("pc-b.codex.json"))
        WeeklyFixture.write(WeeklyFixture.json(["device": "pc-c", "name": "옛 데스크탑"]), devices.appendingPathComponent("pc-c.codex.json"))
        var joined: [String] = []
        let group = DriveShare(folder: devices, device: "pc-a", name: "DESKTOP-1")
        group.deviceAdded = { joined.append($0) }
        func others() -> Int { group.readOthers("codex", now: Date()).count }
        let first = others(), second = others()
        #expect(first == 2 && second == 2 && joined.sorted() == ["노트북", "옛 데스크탑"], "devices join as mine and are announced once")
        #expect(FileManager.default.fileExists(atPath: groupRoot.appendingPathComponent("base/group.json").path))
        #expect(group.status == "연결됨 · 내 기기 3대 (DESKTOP-1, 노트북, 옛 데스크탑)")
        group.setExcluded("pc-c", true)
        group.setExcluded("pc-a", true)
        #expect(others() == 1 && group.status == "연결됨 · 내 기기 2대 (DESKTOP-1, 노트북)", "a device left out is not counted; this one cannot be left out")
        group.setExcluded("pc-c", false)
        group.rename("pc-b", "집 노트북")
        group.merge("pc-c", into: "pc-b")
        let reopened = DriveShare(folder: devices, device: "pc-a", name: "DESKTOP-1")
        _ = reopened.readOthers("codex", now: Date())
        let rows = reopened.listDevices()
        #expect(reopened.status == "연결됨 · 내 기기 2대 (DESKTOP-1, 집 노트북)" && rows.count == 3 && rows[0].id == "pc-a" && rows[0].isThis
                && rows.first { $0.id == "pc-c" }?.mergedInto == "pc-b", "names and merges are kept in the share; merged devices count once")
        reopened.remove("pc-c")
        reopened.remove("pc-a")
        #expect(!FileManager.default.fileExists(atPath: devices.appendingPathComponent("pc-c.codex.json").path)
                && reopened.listDevices().map(\.id).sorted() == ["pc-a", "pc-b"], "taking a device off removes its files; this device stays")
        // group.json as the Windows PCs write it: indented camelCase, every field, null included.
        let text = WeeklyFixture.read(groupRoot.appendingPathComponent("base/group.json"))
        #expect(text.contains("\"defaultOwner\" : null") && text.contains("\"mergedInto\" : null") && text.contains("\"excluded\" : false") && text.contains("\"version\" : 1"))
    }

    @Test func owners() {
        let root = WeeklyFixture.folder("people")
        let devices = root.appendingPathComponent("TokenOverlay/devices")
        for (id, name) in [("pc-me", "PC"), ("pc-me2", "노트북"), ("pc-f", "F-PC"), ("pc-f2", "F-옛PC")] {
            WeeklyFixture.write(WeeklyFixture.json(["device": id, "name": name]), devices.appendingPathComponent("\(id).codex.json"))
        }
        let mineSide = DriveShare(folder: devices, device: "pc-me", name: "PC")
        mineSide.setOwner("pc-f", "친구1")
        mineSide.merge("pc-f2", into: "pc-f")
        func owners(_ side: DriveShare) -> String { side.readShared("codex", now: Date()).map { $0.person ?? "나" }.sorted().joined(separator: ",") }
        let mineOwners = owners(mineSide)
        let friendOwners = owners(DriveShare(folder: devices, device: "pc-f", name: "F-PC"))
        mineSide.setDefaultOwner("AB")
        mineSide.setOwner("pc-me2", "ab")
        let renamedOwners = owners(DriveShare(folder: devices, device: "pc-f", name: "F-PC"))
        #expect(mineOwners == "나,친구1,친구1" && mineSide.status == "연결됨 · 내 기기 2대 (PC, 노트북) · 다른 사람 친구1")
        #expect(friendOwners == "공유 폴더 주인,공유 폴더 주인,나" && renamedOwners == "AB,AB,나")
        let me2 = mineSide.listDevices().first { $0.id == "pc-me2" }, f = mineSide.listDevices().first { $0.id == "pc-f" }
        #expect(me2?.owner == "AB" && me2?.mine == true && f?.owner == "친구1" && f?.mine == false)
    }

    @Test func findingTheFolder() {
        let root = WeeklyFixture.folder("find")
        // ~/Library/CloudStorage/GoogleDrive-<account>/내 드라이브 with and without a TokenOverlay folder.
        let cloud = root.appendingPathComponent("CloudStorage")
        let drive = cloud.appendingPathComponent("GoogleDrive-someone@example.com/내 드라이브")
        try? FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        #expect(DriveShare.detect(cloudStorage: cloud, device: "pc-a", name: nil)?.folder.path == drive.appendingPathComponent("TokenOverlay/devices").path)
        let target = cloud.appendingPathComponent("GoogleDrive-someone@example.com/.shortcut-targets-by-id/1AbC")
        try? FileManager.default.createDirectory(at: target.appendingPathComponent("TokenOverlay"), withIntermediateDirectories: true)
        #expect(DriveShare.detect(cloudStorage: cloud, device: "pc-a", name: nil)?.folder.path == target.appendingPathComponent("TokenOverlay/devices").path,
                "someone else's shared TokenOverlay folder is found under the shortcut targets")
        try? FileManager.default.createDirectory(at: drive.appendingPathComponent("TokenOverlay"), withIntermediateDirectories: true)
        #expect(DriveShare.detect(cloudStorage: cloud, device: "pc-a", name: nil)?.folder.path == drive.appendingPathComponent("TokenOverlay/devices").path)
        #expect(DriveShare.detect(cloudStorage: root.appendingPathComponent("none"), device: "pc-a", name: nil) == nil)
        #expect(DriveShare.sharedTarget(cloud.appendingPathComponent("GoogleDrive-someone@example.com"))?.path == target.path
                && DriveShare.sharedTarget(root) == nil)
        let people = root.appendingPathComponent("people")
        try? FileManager.default.createDirectory(at: people.appendingPathComponent("TokenOverlay/devices"), withIntermediateDirectories: true)
        #expect(DriveShare.pickedRoot(people.appendingPathComponent("TokenOverlay")).path == people.path && DriveShare.pickedRoot(people).path == people.path
                && DriveShare.pickedRoot(root.appendingPathComponent("TokenOverlay-x")).path == root.appendingPathComponent("TokenOverlay-x").path)
    }

    @Test func link() {
        var detects = 0
        var found: DriveShare?
        let link = DriveShareLink(detect: { detects += 1; return found }, enabled: true)
        #expect(link.share() == nil && link.share() == nil && detects == 1 && link.status.hasPrefix("구글 드라이브 찾는 중"),
                "a missing Google Drive is looked for again once a minute, not on every pass")
        link.enabled = false
        #expect(link.share() == nil && link.status.hasPrefix("꺼짐"))
        let root = WeeklyFixture.folder("link")
        let dir = root.appendingPathComponent("TokenOverlay/devices")
        WeeklyFixture.write(WeeklyFixture.json(["device": "LAPTOP"]), dir.appendingPathComponent("LAPTOP.codex.json"))
        let drive = DriveShare(folder: dir, device: "PC1")
        found = drive
        link.enabled = true
        let connected = link.share()
        _ = connected?.readOthers("codex", now: Date())
        #expect(connected === drive && detects == 2 && link.status == "연결됨 · 내 기기 2대 (PC1, LAPTOP)")
        let picked = DriveShareLink(detect: { nil }, enabled: true, folderOverride: root.path, device: "pc-x")
        let pickedShare = picked.share()
        picked.folderOverride = root.appendingPathComponent("missing").path
        #expect(pickedShare?.folder.path == dir.path && picked.share() == nil && picked.status == "지정한 공유 폴더를 찾는 중…",
                "a folder picked by hand is used instead of Google Drive; a missing one is waited for")
    }

    @Test func lastSeenInPlainWords() {
        #expect(DriveShare.ago(30) == "방금" && DriveShare.ago(300) == "5분 전" && DriveShare.ago(3 * 3600) == "3시간 전" && DriveShare.ago(2 * 86400) == "2일 전")
    }

    @Test func symlinkedSessionsRootIsScanned() throws {
        let root = WeeklyFixture.folder("codex-symlink")
        defer { try? FileManager.default.removeItem(at: root) }
        let realSessions = root.appendingPathComponent("backing/sessions", isDirectory: true)
        let linkedSessions = root.appendingPathComponent("codex-home/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: realSessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linkedSessions.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedSessions, withDestinationURL: realSessions)

        WeeklyFixture.write(reading(realNow.addingTimeInterval(-3600), 10) + "\n" + reading(realNow.addingTimeInterval(-58 * 60), 12) + "\n",
                            realSessions.appendingPathComponent("2026/12/14/rollout-symlink.jsonl"))
        let monitor = CodexWeeklyMonitor(roots: [linkedSessions])
        monitor.update(realNow)
        #expect(monitor.footer?.contains("· 나 2% · 다른 곳 10% · 계정 12%") == true)
    }

    @Test func emptyOwnSamplesClearExistingCodexDriveFile() throws {
        let root = WeeklyFixture.folder("codex-clear-drive")
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appendingPathComponent("sessions")
        let shareDir = root.appendingPathComponent("share")
        let ownFile = shareDir.appendingPathComponent("PC1.codex.json")
        let drive = DriveShare(folder: shareDir, device: "PC1")

        // Brand-new empty state does not create a Drive file.
        let empty = CodexWeeklyMonitor(roots: [logs], share: { drive })
        empty.update(realNow)
        #expect(!FileManager.default.fileExists(atPath: ownFile.path))

        // Write own samples under account A, then switch mine to account B (0 samples) → clears file.
        WeeklyFixture.write(reading(realNow.addingTimeInterval(-3600), 10) + "\n" + reading(realNow.addingTimeInterval(-58 * 60), 12) + "\n",
                            logs.appendingPathComponent("rollout-clear.jsonl"))
        let book = AccountBook(path: nil)
        let acctA = AccountBook.key("codex-a"), acctB = AccountBook.key("codex-b")
        book.observe(AccountBook.codex, acctA, nowMs: realNow.addingTimeInterval(-7200).milliseconds)
        book.note(AccountBook.codex, acctB)
        let monitor = CodexWeeklyMonitor(roots: [logs], share: { drive }, accounts: book)
        monitor.update(realNow)
        #expect(WeeklyFixture.read(ownFile).contains("\"samples\":[["))

        book.setMine(AccountBook.codex, acctB)
        monitor.update(realNow.addingTimeInterval(60))
        let cleared = WeeklyFixture.read(ownFile)
        #expect(cleared.contains("\"samples\":[]") && cleared.contains("\"tokens\":[]"),
                "switching to an account with 0 samples clears the previous Drive file")

        // Next empty update must not rewrite the already-cleared file.
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: ownFile.path)
        monitor.update(realNow.addingTimeInterval(120))
        let afterDate = (try FileManager.default.attributesOfItem(atPath: ownFile.path))[.modificationDate] as? Date
        #expect(afterDate == oldDate)

        // Fresh monitor instance after restart does NOT wipe an existing Drive file when no reset occurred,
        // even when local logs yield 0 own samples or the sessions directory is missing/unreadable.
        WeeklyFixture.write(WeeklyFixture.json(["device": "PC1", "samples": [[realNow.milliseconds, 12, resetSeconds * 1000]]]), ownFile)
        let restarted = CodexWeeklyMonitor(roots: [logs], share: { drive }, accounts: book)
        restarted.update(realNow.addingTimeInterval(180))
        #expect(WeeklyFixture.read(ownFile).contains("\"samples\":[["),
                "restarting with 0 own samples must NOT wipe an existing Drive file without an explicit reset")

        let missingLogs = root.appendingPathComponent("unmounted-ssd/sessions")
        #expect(LogTail.jsonlFilesChecked(under: missingLogs.path) == nil)
        #expect(LogTail.jsonlFiles(under: missingLogs.path).isEmpty)
        let unmounted = CodexWeeklyMonitor(roots: [missingLogs], share: { drive }, accounts: book)
        unmounted.update(realNow.addingTimeInterval(240))
        #expect(WeeklyFixture.read(ownFile).contains("\"samples\":[["),
                "restarting when the local sessions directory is inaccessible must preserve the existing Drive file")

        let lockedLogs = root.appendingPathComponent("locked-sessions")
        try FileManager.default.createDirectory(at: lockedLogs, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: lockedLogs.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedLogs.path) }
        #expect(LogTail.jsonlFilesChecked(under: lockedLogs.path) == nil)
        let unreadable = CodexWeeklyMonitor(roots: [lockedLogs], share: { drive }, accounts: book)
        unreadable.update(realNow.addingTimeInterval(250))
        #expect(WeeklyFixture.read(ownFile).contains("\"samples\":[["),
                "permission-denied local sessions root must preserve the existing Drive file")

        // Explicit account reset on a restarted monitor DOES clear the pre-existing Drive file once.
        restarted.resetForAccountSwitch()
        restarted.update(realNow.addingTimeInterval(300))
        #expect(WeeklyFixture.read(ownFile).contains("\"samples\":[]"),
                "explicit resetForAccountSwitch clears the previous Drive file")

        // Normal scan after samples expire (>8 days) clears the Drive file that this process wrote.
        let expRoot = WeeklyFixture.folder("codex-expire-drive")
        defer { try? FileManager.default.removeItem(at: expRoot) }
        let expLogs = expRoot.appendingPathComponent("sessions")
        let expShare = expRoot.appendingPathComponent("share")
        let expOwnFile = expShare.appendingPathComponent("PC1.codex.json")
        let expDrive = DriveShare(folder: expShare, device: "PC1")
        WeeklyFixture.write(reading(realNow.addingTimeInterval(-3600), 10) + "\n", expLogs.appendingPathComponent("rollout-exp.jsonl"))
        let expMonitor = CodexWeeklyMonitor(roots: [expLogs], share: { expDrive })
        expMonitor.update(realNow)
        #expect(WeeklyFixture.read(expOwnFile).contains("\"samples\":[["))
        expMonitor.update(realNow.addingTimeInterval(9 * 86400))
        #expect(WeeklyFixture.read(expOwnFile).contains("\"samples\":[]"),
                "when previously written samples naturally expire under an accessible root, Drive file is cleared")
    }

    @Test func detectPrefersAccountWithExistingTokenOverlayAcrossMultipleDrives() throws {
        let root = WeeklyFixture.folder("multi-drive")
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = root.appendingPathComponent("CloudStorage")
        let driveA = cloud.appendingPathComponent("GoogleDrive-a@work.com/My Drive")
        let driveB = cloud.appendingPathComponent("GoogleDrive-b@personal.com/내 드라이브")
        try FileManager.default.createDirectory(at: driveA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveB, withIntermediateDirectories: true)

        // Neither has TokenOverlay yet → falls back to first valid drive root (A).
        #expect(DriveShare.detect(cloudStorage: cloud, device: "pc-a", name: nil)?.folder.path
                == driveA.appendingPathComponent("TokenOverlay/devices").path)

        // Account B has a shared shortcut TokenOverlay while A has none → picks B's shortcut.
        let shortcutB = cloud.appendingPathComponent("GoogleDrive-b@personal.com/.shortcut-targets-by-id/id123")
        try FileManager.default.createDirectory(at: shortcutB.appendingPathComponent("TokenOverlay"), withIntermediateDirectories: true)
        #expect(DriveShare.detect(cloudStorage: cloud, device: "pc-a", name: nil)?.folder.path
                == shortcutB.appendingPathComponent("TokenOverlay/devices").path)

        // Account B has its own TokenOverlay folder → picks B's own TokenOverlay over both A and shortcut.
        try FileManager.default.createDirectory(at: driveB.appendingPathComponent("TokenOverlay"), withIntermediateDirectories: true)
        #expect(DriveShare.detect(cloudStorage: cloud, device: "pc-a", name: nil)?.folder.path
                == driveB.appendingPathComponent("TokenOverlay/devices").path)
    }

    @Test func mergeCompressesMultiHopChainsAndPreventsCycles() {
        let root = WeeklyFixture.folder("merge-cycles")
        defer { try? FileManager.default.removeItem(at: root) }
        let devices = root.appendingPathComponent("base/devices")
        let groupPath = root.appendingPathComponent("base/group.json")

        // Direct reverse merge must be a no-op (no self-reference / cycle).
        let share = DriveShare(folder: devices, device: "pc-me", name: "ME")
        share.merge("pc-b", into: "pc-a")
        share.merge("pc-a", into: "pc-b")
        let afterReverse = share.listDevices()
        #expect(afterReverse.first { $0.id == "pc-b" }?.mergedInto == "pc-a")
        #expect(afterReverse.first { $0.id == "pc-a" }?.mergedInto == nil, "reverse merge onto merged source is ignored")

        // Pre-existing multi-hop chain on disk (pc-d -> pc-c -> pc-b):
        // merging pc-b into pc-a compresses pc-d, pc-c, and pc-b all straight to pc-a.
        let chainJSON = WeeklyFixture.json([
            "version": 1,
            "defaultOwner": NSNull(),
            "devices": [
                "pc-d": ["name": NSNull(), "excluded": false, "mergedInto": "pc-c", "owner": NSNull()],
                "pc-c": ["name": NSNull(), "excluded": false, "mergedInto": "pc-b", "owner": NSNull()],
                "pc-b": ["name": NSNull(), "excluded": false, "mergedInto": NSNull(), "owner": NSNull()],
                "pc-a": ["name": NSNull(), "excluded": false, "mergedInto": NSNull(), "owner": NSNull()],
            ],
        ])
        WeeklyFixture.write(chainJSON, groupPath)
        let compressed = DriveShare(folder: devices, device: "pc-me", name: "ME")
        compressed.merge("pc-b", into: "pc-a")
        let rows = compressed.listDevices()
        #expect(rows.first { $0.id == "pc-d" }?.mergedInto == "pc-a")
        #expect(rows.first { $0.id == "pc-c" }?.mergedInto == "pc-a")
        #expect(rows.first { $0.id == "pc-b" }?.mergedInto == "pc-a")
        #expect(rows.first { $0.id == "pc-a" }?.mergedInto == nil)

        // Merging a new device into a non-root node (pc-e into pc-c) resolves directly to the final root (pc-a).
        compressed.merge("pc-e", into: "pc-c")
        #expect(compressed.listDevices().first { $0.id == "pc-e" }?.mergedInto == "pc-a")

        // Corrupted cycle on disk (pc-x -> pc-y -> pc-x) must never infinite-loop.
        let cycleJSON = WeeklyFixture.json([
            "version": 1,
            "defaultOwner": NSNull(),
            "devices": [
                "pc-x": ["name": "X", "excluded": false, "mergedInto": "pc-y", "owner": NSNull()],
                "pc-y": ["name": "Y", "excluded": false, "mergedInto": "pc-x", "owner": NSNull()],
            ],
        ])
        WeeklyFixture.write(cycleJSON, groupPath)
        WeeklyFixture.write(WeeklyFixture.json(["device": "pc-x", "name": "X"]), devices.appendingPathComponent("pc-x.codex.json"))
        let cyclic = DriveShare(folder: devices, device: "pc-me", name: "ME")
        _ = cyclic.readShared("codex", now: Date())
        #expect(!cyclic.status.isEmpty)
        cyclic.merge("pc-z", into: "pc-x")
        #expect(cyclic.listDevices().first { $0.id == "pc-z" }?.mergedInto != nil)
    }
}
