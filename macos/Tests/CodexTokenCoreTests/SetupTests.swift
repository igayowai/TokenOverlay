import Foundation
import Testing
@testable import CodexTokenCore

// Ports of the Windows settings probe cases (OverlaySettings.cs SettingsProbe: Parse, Select, Load, SaveReload),
// MenuChecks.cs (--menu-refresh-tests, the part that is not WinForms), the DiagnosticLog rules, the route line of
// OverlayContext.Diagnostics.cs, the first-run rules of OverlayContext.Setup.cs and TelemetrySetup.SetEnabled(false)
// on files. Every file check runs in its own temporary folder.

private func temporaryFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlaySetupTests-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func parse(_ json: String) -> OverlaySettings.LoadResult { OverlaySettings.parse(Data(json.utf8)) }

private func object(_ text: String) -> [String: Any] {
    (try! JSONSerialization.jsonObject(with: Data(text.utf8))) as! [String: Any]
}

@Suite("Settings file (OverlaySettings)")
struct SettingsChecks {
    @Test func defaultsMatchWindows() {
        let s = OverlaySettings()
        #expect(HostApp.allCases.allSatisfy { s.anchor($0) == .insideBottomRight })
        #expect(s.contextRingEnabled && !s.cpuMeterEnabled && s.cacheHitLineEnabled && s.providerLineEnabled)
        #expect(s.cacheWarningEnabled && s.antigravityCompactEnabled && s.dockPillsEnabled && s.driveShareEnabled)
        #expect(s.theme == 0 && s.visibleFields == 639)
        #expect(s.collapsedPrimaryField == SettingsField.total && s.collapsedSecondaryField == SettingsField.contextPercent)
        #expect(!s.manualPlacementEnabled && s.mainAttachment == SettingsAttachment(referencePoint: 2, offsetXDip: -344, offsetYDip: 24))
        #expect(s.overlayScalePercent == 100 && s.driveShareFolder == nil)
    }

    @Test func missingFileGivesDefaultsWithoutWriting() {
        let folder = temporaryFolder()
        let url = folder.appendingPathComponent("settings.json")
        let result = OverlaySettings.loadFromFile(url)
        #expect(result.settings == OverlaySettings() && !result.mustPersist)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func fileWithoutVersionKeepsFieldsAndPlacementAndIsRewritten() {
        let result = parse(#"{"VisibleFields": 3, "ManualPlacementEnabled": true, "ClaudeAnchorMode": 1, "Theme": 2, "CpuMeterEnabled": true}"#)
        #expect(result.mustPersist)
        #expect(result.settings.visibleFields == 3 && result.settings.manualPlacementEnabled)
        // Everything else starts over.
        #expect(result.settings.anchor(.claude) == .insideBottomRight && result.settings.theme == 0 && !result.settings.cpuMeterEnabled)

        let folder = temporaryFolder()
        let url = folder.appendingPathComponent("settings.json")
        try! Data(#"{"VisibleFields": 0}"#.utf8).write(to: url)
        let loaded = OverlaySettings.load(url)
        #expect(loaded.visibleFields == SettingsField.total, "no field left → Total")
        let written = object(try! String(contentsOf: url, encoding: .utf8))
        #expect((written["SettingsVersion"] as? Int) == 1, "Load writes the migrated file back")
    }

    @Test func visibleFieldsSanitized() {
        #expect(parse(#"{"SettingsVersion":1,"VisibleFields":0}"#).settings.visibleFields == SettingsField.total)
        #expect(parse(#"{"SettingsVersion":1,"VisibleFields":4098}"#).settings.visibleFields == 2, "unknown bits dropped")
        #expect(parse(#"{"SettingsVersion":1}"#).settings.visibleFields == 639)
    }

    @Test func legacyAnchorAppliesToEveryApp() {
        let s = parse(#"{"SettingsVersion":1,"AnchorMode":1}"#).settings
        #expect(HostApp.allCases.allSatisfy { s.anchor($0) == .insideTopRight })
    }

    @Test func appsWithoutTheirOwnAnchorKeepClaudes() {
        let s = parse(#"{"SettingsVersion":1,"AnchorMode":0,"ClaudeAnchorMode":3,"CodexAnchorMode":1,"PaseoAnchorMode":2}"#).settings
        #expect(s.anchor(.claude) == .titleBarTopRight && s.anchor(.codex) == .insideTopRight && s.anchor(.paseo) == .insideBottomRight)
        #expect(s.anchor(.openCode) == .titleBarTopRight && s.anchor(.deepSeekHarness) == .titleBarTopRight && s.anchor(.antigravity) == .titleBarTopRight)
        // Codex falls back to the old shared value, not to Claude's.
        let codex = parse(#"{"SettingsVersion":1,"ClaudeAnchorMode":0}"#).settings
        #expect(codex.anchor(.codex) == .insideBottomRight && codex.anchor(.openCode) == .auto)
    }

    @Test func unknownAnchorBecomesTitleBar() {
        let s = parse(#"{"SettingsVersion":1,"ClaudeAnchorMode":9,"CodexAnchorMode":-1}"#).settings
        #expect(s.anchor(.claude) == .titleBarTopRight && s.anchor(.codex) == .titleBarTopRight)
        #expect(SettingsAnchor.sanitize(nil) == .insideBottomRight)
    }

    @Test func themeOutsideTheChoicesIsAuto() {
        #expect(parse(#"{"SettingsVersion":1,"Theme":5}"#).settings.theme == 0)
        #expect(parse(#"{"SettingsVersion":1,"Theme":2}"#).settings.theme == 2)
    }

    @Test func collapsedFieldsNeverTheSame() {
        let both64 = parse(#"{"SettingsVersion":1,"CollapsedPrimaryField":64,"CollapsedSecondaryField":64}"#).settings
        #expect(both64.collapsedPrimaryField == 64 && both64.collapsedSecondaryField == SettingsField.total)
        let both1 = parse(#"{"SettingsVersion":1,"CollapsedPrimaryField":1,"CollapsedSecondaryField":1}"#).settings
        #expect(both1.collapsedPrimaryField == 1 && both1.collapsedSecondaryField == 64)
        let twoBits = parse(#"{"SettingsVersion":1,"CollapsedPrimaryField":3,"CollapsedSecondaryField":2048}"#).settings
        #expect(twoBits.collapsedPrimaryField == SettingsField.total && twoBits.collapsedSecondaryField == SettingsField.contextPercent)
    }

    @Test func selectingTheOtherSlotsFieldSwaps() {
        var s = OverlaySettings()
        let swapped = s.selectCollapsedField(.primary, SettingsField.contextPercent)
        #expect(swapped && s.collapsedPrimaryField == SettingsField.contextPercent && s.collapsedSecondaryField == SettingsField.total)
        let unchanged = s.selectCollapsedField(.primary, SettingsField.contextPercent)
        #expect(!unchanged)
        let output = s.selectCollapsedField(.secondary, SettingsField.output)
        #expect(output && s.collapsedSecondaryField == SettingsField.output)
        let refused = [s.selectCollapsedField(.secondary, 0), s.selectCollapsedField(.secondary, 3), s.selectCollapsedField(.primary, 1 << 10)]
        #expect(refused == [false, false, false])
    }

    @Test func placementAndScaleSanitized() {
        let far = parse(#"{"SettingsVersion":1,"MainAttachment":{"ReferencePoint":1,"OffsetXDip":5000,"OffsetYDip":0},"OverlayScalePercent":10}"#).settings
        #expect(far.mainAttachment == .defaultMain && far.overlayScalePercent == 60)
        let point = parse(#"{"SettingsVersion":1,"MainAttachment":{"ReferencePoint":9,"OffsetXDip":1,"OffsetYDip":1},"OverlayScalePercent":500}"#).settings
        #expect(point.mainAttachment == .defaultMain && point.overlayScalePercent == 130)
        let kept = parse(#"{"SettingsVersion":1,"MainAttachment":{"ReferencePoint":7,"OffsetXDip":-12.5,"OffsetYDip":40}}"#).settings
        #expect(kept.mainAttachment == SettingsAttachment(referencePoint: 7, offsetXDip: -12.5, offsetYDip: 40) && kept.overlayScalePercent == 100)
    }

    @Test func blankShareFolderMeansFoundOnItsOwn() {
        #expect(parse(#"{"SettingsVersion":1,"DriveShareFolder":"  "}"#).settings.driveShareFolder == nil)
        #expect(parse(#"{"SettingsVersion":1,"DriveShareFolder":"/Volumes/x"}"#).settings.driveShareFolder == "/Volumes/x")
    }

    @Test func brokenFilesGiveDefaults() {
        for json in ["{", "[1,2]", "null", #"{"SettingsVersion":1,"Theme":"dark"}"#, #"{"SettingsVersion":1,"CpuMeterEnabled":1}"#,
                     #"{"SettingsVersion":1,"ContextRingEnabled":false,"VisibleFields":2.5}"#] {
            let result = parse(json)
            #expect(result.settings == OverlaySettings() && !result.mustPersist, "\(json)")
        }
    }

    @Test func namesReadWithoutCase() {
        let s = parse(#"{"settingsversion":1,"cpumeterenabled":true,"codexanchormode":1}"#).settings
        #expect(s.cpuMeterEnabled && s.anchor(.codex) == .insideTopRight)
    }

    @Test func saveAndReloadKeepEverything() {
        let folder = temporaryFolder()
        let url = folder.appendingPathComponent("sub/settings.json")
        var s = parse(#"{"SettingsVersion":1,"FutureKey":{"a":1},"Theme":1}"#).settings
        s.setAnchor(.codex, .insideTopRight)
        s.setAnchor(.claude, .auto)
        s.cpuMeterEnabled = true
        s.driveShareFolder = "/Users/someone/Drive"
        s.setHidden(.paseo, true)
        s.selectCollapsedField(.secondary, SettingsField.output)
        #expect(s.trySave(url))
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("tmp").path), "no temporary file left")
        let reloaded = OverlaySettings.load(url)
        #expect(reloaded == s)
        let written = object(try! String(contentsOf: url, encoding: .utf8))
        #expect((written["AnchorMode"] as? Int) == 0, "AnchorMode still written, as Claude's")
        #expect((written["FutureKey"] as? [String: Any])?["a"] as? Int == 1, "keys this build does not know are kept")
        #expect((written["CapsuleHidden"] as? [String: Bool])?[HostApp.paseo.bundleID] == true)
        #expect(written["DriveShareFolder"] as? String == "/Users/someone/Drive")
        // A second save over an existing file.
        s.theme = 2
        #expect(s.trySave(url) && OverlaySettings.load(url).theme == 2)
    }

    /// DockPillsChecks: the four per-service pill keys default on (missing = on) and survive a save and reload.
    /// Windows PaseoCompactEnabled (174ed1b): on unless switched off, kept through a save.
    @Test func paseoCompactSwitch() {
        #expect(OverlaySettings().paseoCompactEnabled && parse(#"{"SettingsVersion":1}"#).settings.paseoCompactEnabled)
        #expect(!parse(#"{"SettingsVersion":1,"PaseoCompactEnabled":false}"#).settings.paseoCompactEnabled)
        let url = temporaryFolder().appendingPathComponent("settings.json")
        var s = OverlaySettings()
        s.paseoCompactEnabled = false
        #expect(s.trySave(url) && OverlaySettings.load(url) == s && !OverlaySettings.load(url).paseoCompactEnabled)
    }

    @Test func m6MonitorSwitchDefaultOnAndRoundTrip() {
        #expect(OverlaySettings().m6MonitorEnabled && parse(#"{"SettingsVersion":1}"#).settings.m6MonitorEnabled)
        #expect(!parse(#"{"SettingsVersion":1,"M6MonitorEnabled":false}"#).settings.m6MonitorEnabled)
        #expect(!parse(#"{"SettingsVersion":1,"m6monitorenabled":false}"#).settings.m6MonitorEnabled)
        let url = temporaryFolder().appendingPathComponent("settings.json")
        var s = OverlaySettings()
        s.m6MonitorEnabled = false
        #expect(s.trySave(url))
        let reloaded = OverlaySettings.load(url)
        #expect(reloaded == s && !reloaded.m6MonitorEnabled)
        let written = object(try! String(contentsOf: url, encoding: .utf8))
        #expect((written["M6MonitorEnabled"] as? Bool) == false)
    }

    @Test func pillSwitchesDefaultOnAndRoundTrip() {
        let d = OverlaySettings()
        #expect(d.dockPillsAntigravity && d.dockPillsCodex && d.dockPillsClaude && d.dockPillsOpenCode && d.dockPillsSilkCompute)
        #expect(parse(#"{"SettingsVersion":1}"#).settings == d, "missing keys = on")
        let read = parse(#"{"SettingsVersion":1,"DockPillsCodex":false,"DockPillsOpenCode":false,"DockPillsSilkCompute":false}"#).settings
        #expect(read.dockPillsAntigravity && !read.dockPillsCodex && read.dockPillsClaude && !read.dockPillsOpenCode && !read.dockPillsSilkCompute)
        let url = temporaryFolder().appendingPathComponent("settings.json")
        for service in PillService.allCases {
            var s = OverlaySettings()
            s.setPillsShown(service, false)
            #expect(!s.pillsShown(service) && s.trySave(url))
            let reloaded = OverlaySettings.load(url)
            #expect(reloaded == s && !reloaded.pillsShown(service), "\(service)")
            let written = object(try! String(contentsOf: url, encoding: .utf8))
            for key in ["DockPillsAntigravity", "DockPillsCodex", "DockPillsClaude", "DockPillsOpenCode", "DockPillsSilkCompute"] {
                #expect(written[key] is Bool, "\(key) written")
            }
        }
    }

    @Test func saveFailsWhereNothingCanBeWritten() {
        let folder = temporaryFolder()
        let blocker = folder.appendingPathComponent("file")
        try! Data("x".utf8).write(to: blocker)
        #expect(!OverlaySettings().trySave(blocker.appendingPathComponent("settings.json")))
    }

    @Test func brokenCapsuleHiddenOnlyLosesItself() {
        let s = parse(#"{"SettingsVersion":1,"CapsuleHidden":"x","Theme":2}"#).settings
        #expect(s.capsuleHidden.isEmpty && s.theme == 2)
    }

    @Test func earlierUserDefaultsKeysMigrateOnce() {
        let folder = temporaryFolder()
        let url = folder.appendingPathComponent("settings.json")
        let earlier: [String: Any] = ["anchor.codex": 1, "anchor.paseo": 7, "capsuleHidden.\(HostApp.claude.bundleID)": true, "other": "x"]
        let first = OverlaySettings.loadForApp(url, userDefaults: earlier)
        #expect(first.settings.anchor(.codex) == .insideTopRight && first.settings.anchor(.paseo) == .titleBarTopRight)
        #expect(first.settings.isHidden(.claude) && !first.settings.isHidden(.codex))
        #expect(first.note.contains("earlier keys") && FileManager.default.fileExists(atPath: url.path))
        // The file now wins over the old keys.
        let second = OverlaySettings.loadForApp(url, userDefaults: ["anchor.codex": 3])
        #expect(second.settings.anchor(.codex) == .insideTopRight && second.note == "settings.json read")
        // Nothing earlier: defaults are written.
        let fresh = folder.appendingPathComponent("fresh/settings.json")
        let none = OverlaySettings.loadForApp(fresh, userDefaults: [:])
        #expect(none.settings == OverlaySettings() && none.note == "settings.json made with defaults")
    }

    @Test func unreadableFileFallsBackToEarlierKeys() {
        let folder = temporaryFolder()
        let url = folder.appendingPathComponent("settings.json")
        try! Data(#"{"SettingsVersion":1,"CodexAnchorMode":3}"#.utf8).write(to: url)
        try! FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let result = OverlaySettings.loadForApp(url, userDefaults: ["anchor.codex": 1])
        #expect(result.settings.anchor(.codex) == .insideTopRight && result.note.contains("unreadable"))
    }
}

@Suite("Diagnostics log (DiagnosticLog)")
struct DiagnosticLogChecks {
    private static func date(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter.date(from: text)!
    }

    @Test func lineFormatAsWindows() throws {
        let folder = temporaryFolder()
        let at = Self.date("2026-12-05 09:07:03.042")
        let log = DiagnosticLog(folder: folder, now: { at }, home: "/Users/tester", userName: "tester")
        log.info("route", "Codex · connected True")
        log.error("report", "first\r\nsecond")
        let text = try String(contentsOf: folder.appendingPathComponent("overlay-20261205.log"), encoding: .utf8)
        #expect(text == "2026-12-05 09:07:03.042 [INFO] route: Codex · connected True\n"
                + "2026-12-05 09:07:03.042 [ERROR] report: first\n    second\n")
    }

    @Test func changeWritesOnlyNewValues() throws {
        let folder = temporaryFolder()
        let log = DiagnosticLog(folder: folder, home: "/Users/tester", userName: "tester")
        log.change("route", "a")
        log.change("route", "a")
        log.change("route", "b")
        log.change("telemetry", "a")
        let lines = log.logFiles().flatMap { (try? String(contentsOf: $0, encoding: .utf8))?.split(separator: "\n") ?? [] }
        #expect(lines.count == 3)
        #expect(log.lastValue("route") == "b" && log.lastValue("none") == nil)
    }

    @Test func homeAndUserNameScrubbed() {
        let log = DiagnosticLog(folder: temporaryFolder(), home: "/Users/tester", userName: "tester")
        #expect(log.scrub("open /Users/tester/.codex/config.toml as TESTER") == "open ~/.codex/config.toml as %USERNAME%")
        // Names shorter than three letters are left (they would match ordinary words).
        let short = DiagnosticLog(folder: temporaryFolder(), home: "/Users/ab", userName: "ab")
        #expect(short.scrub("/Users/ab/x about") == "~/x about")
    }

    @Test func dayStopsAtTwoMegabytes() throws {
        let folder = temporaryFolder()
        let at = Self.date("2026-12-05 10:00:00.000")
        let log = DiagnosticLog(folder: folder, now: { at }, home: "/Users/tester", userName: "tester")
        let url = log.fileURL(for: at)
        try Data(count: Int(DiagnosticLog.dayLimit)).write(to: url)
        log.info("x", "more")
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int == Int(DiagnosticLog.dayLimit))
    }

    @Test func sevenDaysKept() throws {
        let folder = temporaryFolder()
        let now = Self.date("2026-12-05 10:00:00.000")
        let old = folder.appendingPathComponent("overlay-20261127.log"), recent = folder.appendingPathComponent("overlay-20261130.log")
        let other = folder.appendingPathComponent("notes.txt")
        for url in [old, recent, other] { try Data("x\n".utf8).write(to: url) }
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 86_400)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-5 * 86_400)], ofItemAtPath: recent.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-30 * 86_400)], ofItemAtPath: other.path)
        let log = DiagnosticLog(folder: folder, now: { now }, home: "/Users/tester", userName: "tester")
        log.info("start", "x")
        #expect(!FileManager.default.fileExists(atPath: old.path), "older than seven days: removed when a day's file begins")
        #expect(FileManager.default.fileExists(atPath: recent.path) && FileManager.default.fileExists(atPath: other.path))
    }

    @Test func reportZipHoldsSummaryAndLogs() throws {
        let folder = temporaryFolder()
        let desktop = temporaryFolder()
        let at = Self.date("2026-12-05 19:30:00.000")
        let log = DiagnosticLog(folder: folder.appendingPathComponent("logs"), now: { at }, home: "/Users/tester", userName: "tester")
        log.info("start", "TokenOverlay test")
        let zip = try log.createReport(summary: "settings /Users/tester/Drive\n", destination: desktop, deviceID: "pc-12345678")
        #expect(zip.lastPathComponent == "TokenOverlay-log-pc-12345678-20261205-1930.zip")
        // The zip's own entries, as Windows' Explorer lists them: no __MACOSX/._* resource-fork copies.
        let list = Process(), listed = Pipe()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        list.arguments = ["-1", zip.path]
        list.standardOutput = listed
        try list.run()
        list.waitUntilExit()
        let entries = String(decoding: listed.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").map(String.init).sorted()
        #expect(entries == ["overlay-20261205.log", "summary.txt"])
        let out = temporaryFolder()
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, out.path]
        try unzip.run()
        unzip.waitUntilExit()
        let names = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        #expect(names == ["overlay-20261205.log", "summary.txt"])
        let summary = try String(contentsOf: out.appendingPathComponent("summary.txt"), encoding: .utf8)
        #expect(summary.hasSuffix("settings ~/Drive\n"), "summary scrubbed")
        // Made again in the same minute: replaced, not an error.
        #expect(try log.createReport(summary: "x", destination: desktop, deviceID: "pc-12345678") == zip)
    }

    @Test func deviceIdFromTheMachineId() {
        let id = DeviceIdentity.fromMachineGuid("1A2B3C4D-0000-1111-2222-333344445555")
        #expect(id.range(of: "^pc-[0-9a-f]{8}$", options: .regularExpression) != nil)
        #expect(id == DeviceIdentity.fromMachineGuid("  1a2b3c4d-0000-1111-2222-333344445555 "))
        #expect(id != DeviceIdentity.fromMachineGuid("1A2B3C4D-0000-1111-2222-333344445556"))
    }

    @Test func routeLineCarriesTheReasonButNoTitle() {
        let title = "내 비밀 채팅 제목"
        let unmatched = ActiveThreadRouteStatus(threadID: nil, activeWindowCount: 0, isConnected: false, version: 1,
                                                socketPath: nil, lastError: CodexTitleRoute.unmatched)
        let line = DiagnosticLines.route(app: "Codex", route: unmatched, title: title, homeScreen: false)
        #expect(line == "Codex · connected False · windows 0 · chat none · title 10 chars · 현재 화면 제목과 일치하는 유일한 로컬 채팅을 확인할 수 없음")
        #expect(!line.contains(title))
        let known = ActiveThreadRouteStatus(threadID: "019a2b3c-4d5e-6f70-8192-a3b4c5d6e7f8", activeWindowCount: 1, isConnected: true,
                                            version: 2, socketPath: nil, lastError: nil)
        #expect(DiagnosticLines.route(app: "Codex", route: known, title: "Codex", homeScreen: true)
                == "Codex · connected True · windows 1 · chat 019a…d6e7f8 · title home")
        #expect(DiagnosticLines.route(app: "Codex", route: known, title: nil, homeScreen: false).hasSuffix("title none"))
    }
}

@Suite("Screen change (MenuDisplayRefresh)")
struct ScreenChangeChecks {
    @Test func firstNoteOnlyRemembers() {
        let watch = DisplayWatch()
        let fourK = DisplayWatch.key([(CGRect(x: 0, y: 0, width: 1920, height: 1080), 2)])
        #expect(!watch.note(fourK) && !watch.note(fourK), "first opening only notes the screens")
        let fhd = DisplayWatch.key([(CGRect(x: 0, y: 0, width: 1920, height: 1080), 1)])
        #expect(watch.note(fhd), "scale change seen")
        #expect(!watch.note(fhd))
        #expect(watch.note(DisplayWatch.key([(CGRect(x: 0, y: 0, width: 1280, height: 720), 1)])), "size change seen")
    }

    @Test func keyNamesEveryScreen() {
        let key = DisplayWatch.key([(CGRect(x: 0, y: 0, width: 1512, height: 982), 2), (CGRect(x: 1512, y: 0, width: 2560, height: 1440), 1.5)])
        #expect(key == "0,0 1512x982@2;1512,0 2560x1440@1.5")
        #expect(key.split(separator: ";").count == 2 && key.contains("@"))
    }
}

@Suite("First start and notices (OverlayContext.Setup)")
struct FirstRunChecks {
    @Test func loginSwitchedOnOnlyOnTheFirstStart() {
        #expect(FirstRun.shouldRegisterLogin(firstRun: true, state: .notRegistered))
        #expect(FirstRun.shouldRegisterLogin(firstRun: true, state: .notFound), "never registered reads notFound on macOS 27")
        #expect(!FirstRun.shouldRegisterLogin(firstRun: false, state: .notFound))
        #expect(!FirstRun.shouldRegisterLogin(firstRun: false, state: .notRegistered), "a later start never switches it back on")
        #expect(!FirstRun.shouldRegisterLogin(firstRun: true, state: .requiresApproval), "turned off in System Settings: left off")
        #expect(!FirstRun.shouldRegisterLogin(firstRun: true, state: .enabled))
    }

    @Test func noticesAsWindows() {
        #expect(FirstRun.notice(firstRun: true, telemetryTurnedOn: false) == nil)
        let first = FirstRun.notice(firstRun: true, telemetryTurnedOn: true)
        #expect(first?.title == "TokenOverlay 첫 실행" && first?.text == "자동 실행과 모델 속도 계측을 켰음. Codex와 Claude를 한 번 껐다 켜면 '모델' 줄이 나옴.")
        let later = FirstRun.notice(firstRun: false, telemetryTurnedOn: true)
        #expect(later?.title == "TokenOverlay" && later?.text == "모델 속도 계측을 다시 켰음. Codex와 Claude를 한 번 껐다 켜면 '모델' 줄이 나옴.")
        #expect(Notices.saveFailed("배치") == "배치 설정을 저장하지 못했음.")
        #expect(Notices.startupFailed("x") == "자동 실행 설정을 변경하지 못했음: x")
    }

    @Test func telemetryTurnedOnOnlyFromOff() {
        #expect(FirstRun.telemetryTurnedOn(before: (.off, .on), after: (.on, .on)))
        #expect(FirstRun.telemetryTurnedOn(before: (.appMissing, .off), after: (.appMissing, .on)))
        #expect(!FirstRun.telemetryTurnedOn(before: (.on, .conflict), after: (.on, .conflict)))
        #expect(!FirstRun.telemetryTurnedOn(before: (.off, .off), after: (.off, .off)), "a failed write is not 'switched on'")
    }

    @Test func oneSaveFailureNoticePerRun() {
        let gate = OnceGate()
        #expect(gate.take() && !gate.take() && !gate.take())
    }
}

@Suite("Telemetry off on files (TelemetrySetup.SetEnabled(false))")
struct TelemetryUnlinkChecks {
    private let endpoint = TelemetryReceiver.defaultEndpoint
    private let userSettings = """
    {
      "model": "opus",
      "env": {
        "MY_KEY": "1"
      }
    }

    """
    private let userConfig = "model = \"gpt-5\"\n\n[features]\nx = true\n"

    /// A temporary home with Claude's settings and Codex's config connected the way TelemetryLink connects them.
    private func connectedHome() throws -> (claude: URL, codex: URL, backups: URL) {
        let home = temporaryFolder()
        let claude = home.appendingPathComponent(".claude/settings.json")
        let codex = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        let change = try TelemetrySetup.connectClaude(settings: userSettings, ownership: nil, endpoint: endpoint)
        try change.settings!.write(to: claude, atomically: true, encoding: .utf8)
        if case .write(let record) = change.ownership {
            try record.write(to: TelemetrySetup.claudeOwnershipURL(settings: claude), atomically: true, encoding: .utf8)
        }
        try TelemetrySetup.connectCodex(config: userConfig, endpoint: endpoint).config!.write(to: codex, atomically: true, encoding: .utf8)
        return (claude, codex, home.appendingPathComponent("backups"))
    }

    @Test func takesBackOnlyWhatWasAdded() throws {
        let files = try connectedHome()
        let outcome = TelemetryUnlink.disconnect(claudeSettings: files.claude, codexConfig: files.codex, backupFolder: files.backups, endpoint: endpoint)
        #expect(outcome.problems.isEmpty && outcome.claude == .off && outcome.codex == .off)
        let claude = object(try String(contentsOf: files.claude, encoding: .utf8))
        #expect(NSDictionary(dictionary: claude).isEqual(to: object(userSettings)), "the user's keys stay, ours go")
        #expect(!FileManager.default.fileExists(atPath: TelemetrySetup.claudeOwnershipURL(settings: files.claude).path), "record removed")
        let codex = try String(contentsOf: files.codex, encoding: .utf8)
        #expect(codex.trimmingCharacters(in: .whitespacesAndNewlines) == userConfig.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(!codex.contains("TokenOverlay"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.backups.path).count == 2, "both files backed up first")
        // A second run changes nothing.
        let again = TelemetryUnlink.disconnect(claudeSettings: files.claude, codexConfig: files.codex, backupFolder: files.backups, endpoint: endpoint)
        #expect(again.written.isEmpty && again.claude == .off && again.codex == .off)
    }

    @Test func appsNotInstalledAreLeftAlone() {
        let home = temporaryFolder()
        let outcome = TelemetryUnlink.disconnect(claudeSettings: home.appendingPathComponent(".claude/settings.json"),
                                                 codexConfig: home.appendingPathComponent(".codex/config.toml"),
                                                 backupFolder: home.appendingPathComponent("backups"), endpoint: endpoint)
        #expect(outcome.claude == .appMissing && outcome.codex == .appMissing && outcome.written.isEmpty && outcome.problems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude").path))
    }

    @Test func anotherExporterIsNotTouched() throws {
        let home = temporaryFolder()
        let claude = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        let foreign = #"{"env":{"OTEL_EXPORTER_OTLP_ENDPOINT":"http://elsewhere:4318"}}"#
        try foreign.write(to: claude, atomically: true, encoding: .utf8)
        let outcome = TelemetryUnlink.disconnect(claudeSettings: claude, codexConfig: home.appendingPathComponent(".codex/config.toml"),
                                                 backupFolder: home.appendingPathComponent("backups"), endpoint: endpoint)
        #expect(outcome.written.isEmpty)
        #expect(try String(contentsOf: claude, encoding: .utf8) == foreign)
    }

    @Test func safetyChecksRefuseOtherChanges() {
        #expect(TelemetryUnlink.onlyEnvRemoved(old: #"{"a":1,"env":{"OTEL_LOGS_EXPORTER":"otlp","MINE":"1"}}"#,
                                               new: #"{"a":1,"env":{"MINE":"1"}}"#, endpoint: endpoint))
        #expect(!TelemetryUnlink.onlyEnvRemoved(old: #"{"a":1,"env":{"MINE":"1"}}"#, new: #"{"a":1,"env":{}}"#, endpoint: endpoint),
                "a key that is not ours")
        #expect(!TelemetryUnlink.onlyEnvRemoved(old: #"{"a":1,"env":{}}"#, new: #"{"a":2,"env":{}}"#, endpoint: endpoint))
        #expect(TelemetryUnlink.onlyLinesRemoved(old: "a\nb\nc\n", new: "a\nc\n"))
        #expect(!TelemetryUnlink.onlyLinesRemoved(old: "a\nb\n", new: "a\nx"))
        #expect(!TelemetryUnlink.onlyLinesRemoved(old: "a\nb\n", new: "a\nb\n"), "nothing removed")
    }

    @Test func unreadableFilesPreserveOriginalsAndOwnership() throws {
        let home = temporaryFolder()
        let claude = home.appendingPathComponent(".claude/settings.json")
        let ownership = TelemetrySetup.claudeOwnershipURL(settings: claude)
        let codex = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Missing file vs invalid UTF-8 vs dangling symlink.
        #expect(TelemetryUnlink.readOptionalUTF8(claude) == .missing)
        let invalidUTF8 = Data([0xFF, 0xFE, 0x00])
        try invalidUTF8.write(to: claude)
        try #"{"endpoint":"http://127.0.0.1:43189","createdEnv":false,"added":{}}"#.write(to: ownership, atomically: true, encoding: .utf8)
        #expect(TelemetryUnlink.readOptionalUTF8(claude) == .unreadable)

        let outcome = TelemetryUnlink.disconnect(claudeSettings: claude, codexConfig: codex,
                                                 backupFolder: home.appendingPathComponent("backups"), endpoint: endpoint)
        #expect(outcome.claude == nil && !outcome.problems.isEmpty && outcome.written.isEmpty,
                "unreadable settings must report an error instead of treating the file as absent")
        #expect(try Data(contentsOf: claude) == invalidUTF8, "original unreadable settings must be preserved")
        #expect(FileManager.default.fileExists(atPath: ownership.path), "ownership record must NOT be deleted on read failure")

        // Unreadable ownership record must also abort and keep both files.
        try userSettings.write(to: claude, atomically: true, encoding: .utf8)
        try invalidUTF8.write(to: ownership)
        let badOwner = TelemetryUnlink.disconnect(claudeSettings: claude, codexConfig: codex,
                                                  backupFolder: home.appendingPathComponent("backups"), endpoint: endpoint)
        #expect(!badOwner.problems.isEmpty && badOwner.written.isEmpty)
        #expect(try Data(contentsOf: ownership) == invalidUTF8)

        // Dangling symlink is treated as unreadable, not missing.
        let dangling = home.appendingPathComponent("dangling.json")
        try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: "/nonexistent/target.json")
        #expect(TelemetryUnlink.readOptionalUTF8(dangling) == .unreadable)
    }

    @Test func symlinkedSettingsPreserveSymlinkAndTargetPermissions() throws {
        let home = temporaryFolder()
        let backing = home.appendingPathComponent("dotfiles", isDirectory: true)
        let claudeDir = home.appendingPathComponent(".claude", isDirectory: true)
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: backing, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)

        let realClaude = backing.appendingPathComponent("settings.json")
        let realCodex = backing.appendingPathComponent("config.toml")
        let claudeLink = claudeDir.appendingPathComponent("settings.json")
        let codexLink = codexDir.appendingPathComponent("config.toml")

        let change = try TelemetrySetup.connectClaude(settings: userSettings, ownership: nil, endpoint: endpoint)
        try change.settings!.write(to: realClaude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realClaude.path)
        if case .write(let record) = change.ownership {
            try record.write(to: TelemetrySetup.claudeOwnershipURL(settings: claudeLink), atomically: true, encoding: .utf8)
        }
        try TelemetrySetup.connectCodex(config: userConfig, endpoint: endpoint).config!.write(to: realCodex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: realCodex.path)

        try FileManager.default.createSymbolicLink(at: claudeLink, withDestinationURL: realClaude)
        try FileManager.default.createSymbolicLink(at: codexLink, withDestinationURL: realCodex)

        let backups = home.appendingPathComponent("backups")
        let outcome = TelemetryUnlink.disconnect(claudeSettings: claudeLink, codexConfig: codexLink, backupFolder: backups, endpoint: endpoint)
        #expect(outcome.problems.isEmpty && outcome.claude == .off && outcome.codex == .off)

        // Symlinks must remain symlinks (not replaced by regular files).
        var claudeLinkStat = stat()
        #expect(lstat(claudeLink.path, &claudeLinkStat) == 0 && (claudeLinkStat.st_mode & S_IFMT) == S_IFLNK)
        var codexLinkStat = stat()
        #expect(lstat(codexLink.path, &codexLinkStat) == 0 && (codexLinkStat.st_mode & S_IFMT) == S_IFLNK)

        // Target files hold the updated content and preserve their original permissions (never 0777/0755).
        var realClaudeStat = stat()
        #expect(stat(realClaude.path, &realClaudeStat) == 0 && (realClaudeStat.st_mode & 0o777) == 0o600)
        var realCodexStat = stat()
        #expect(stat(realCodex.path, &realCodexStat) == 0 && (realCodexStat.st_mode & 0o777) == 0o640)
        #expect(NSDictionary(dictionary: object(try String(contentsOf: realClaude, encoding: .utf8))).isEqual(to: object(userSettings)))
        #expect(!((try String(contentsOf: realCodex, encoding: .utf8)).contains("TokenOverlay")))

        // Backups contain the pre-disconnect content (not symlinks pointing at the modified target).
        let backupFiles = try FileManager.default.contentsOfDirectory(atPath: backups.path).map { backups.appendingPathComponent($0) }
        #expect(backupFiles.count == 2)
        for backup in backupFiles {
            var st = stat()
            #expect(lstat(backup.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG)
        }
        let codexBackup = try #require(backupFiles.first { $0.lastPathComponent.contains("config.toml") })
        #expect((try String(contentsOf: codexBackup, encoding: .utf8)).contains("TokenOverlay"))

        // Creating a brand-new file with writePreservingMode defaults to 0o600.
        let fresh = home.appendingPathComponent("fresh-secret.json")
        try TelemetryUnlink.writePreservingMode("{\"ok\":true}\n", to: fresh)
        var freshStat = stat()
        #expect(stat(fresh.path, &freshStat) == 0 && (freshStat.st_mode & 0o777) == 0o600)
    }

    @Test func disconnectRevalidatesStatAndKeepsResolvedPathOnConcurrentEdit() throws {
        let home = temporaryFolder()
        let backing = home.appendingPathComponent("dotfiles", isDirectory: true)
        let decoyDir = home.appendingPathComponent("decoy", isDirectory: true)
        let claudeDir = home.appendingPathComponent(".claude", isDirectory: true)
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        for dir in [backing, decoyDir, claudeDir, codexDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let realClaude = backing.appendingPathComponent("settings.json")
        let realCodex = backing.appendingPathComponent("config.toml")
        let decoyClaude = decoyDir.appendingPathComponent("settings.json")
        let decoyCodex = decoyDir.appendingPathComponent("config.toml")
        let claudeLink = claudeDir.appendingPathComponent("settings.json")
        let codexLink = codexDir.appendingPathComponent("config.toml")

        let change = try TelemetrySetup.connectClaude(settings: userSettings, ownership: nil, endpoint: endpoint)
        try change.settings!.write(to: realClaude, atomically: true, encoding: .utf8)
        if case .write(let record) = change.ownership {
            try record.write(to: TelemetrySetup.claudeOwnershipURL(settings: claudeLink), atomically: true, encoding: .utf8)
        }
        let connectedCodex = TelemetrySetup.connectCodex(config: userConfig, endpoint: endpoint).config!
        try connectedCodex.write(to: realCodex, atomically: true, encoding: .utf8)
        try #"{"decoy":true}"#.write(to: decoyClaude, atomically: true, encoding: .utf8)
        try "decoy = true\n".write(to: decoyCodex, atomically: true, encoding: .utf8)

        try FileManager.default.createSymbolicLink(at: claudeLink, withDestinationURL: realClaude)
        try FileManager.default.createSymbolicLink(at: codexLink, withDestinationURL: realCodex)

        #expect(TelemetryUnlink.resolvePath(claudeLink.path) == realClaude.resolvingSymlinksInPath().path)
        #expect(TelemetryUnlink.fileStamp(realClaude.path) != nil)

        var hits: [String: Int] = [:]
        let realClaudeResolved = TelemetryUnlink.resolvePath(realClaude.path)
        let realCodexResolved = TelemetryUnlink.resolvePath(realCodex.path)
        let outcome = TelemetryUnlink.disconnect(
            claudeSettings: claudeLink,
            codexConfig: codexLink,
            backupFolder: home.appendingPathComponent("backups"),
            endpoint: endpoint
        ) { resolvedPath in
            let count = (hits[resolvedPath] ?? 0) + 1
            hits[resolvedPath] = count
            guard count == 1 else { return }
            if resolvedPath == realClaudeResolved {
                // Concurrently add a user key and flip the symlink to decoy; disconnect must retry on the SAME resolvedPath.
                let updated = try! String(contentsOfFile: resolvedPath, encoding: .utf8)
                    .replacingOccurrences(of: "\"MY_KEY\": \"1\"", with: "\"MY_KEY\": \"1\",\n    \"CONCURRENT\": \"kept\"")
                try! updated.write(toFile: resolvedPath, atomically: true, encoding: .utf8)
                try? FileManager.default.removeItem(at: claudeLink)
                try? FileManager.default.createSymbolicLink(at: claudeLink, withDestinationURL: decoyClaude)
            } else if resolvedPath == realCodexResolved {
                let updated = "concurrent = 1\n" + (try! String(contentsOfFile: resolvedPath, encoding: .utf8))
                try! updated.write(toFile: resolvedPath, atomically: true, encoding: .utf8)
                try? FileManager.default.removeItem(at: codexLink)
                try? FileManager.default.createSymbolicLink(at: codexLink, withDestinationURL: decoyCodex)
            }
        }

        #expect(outcome.problems.isEmpty && outcome.claude == .off && outcome.codex == .off)
        #expect(hits[realClaudeResolved] == 2 && hits[realCodexResolved] == 2, "both files re-read once after stat change")
        let claudeAfter = object(try String(contentsOf: realClaude, encoding: .utf8))
        #expect((claudeAfter["env"] as? [String: Any])?["CONCURRENT"] as? String == "kept",
                "concurrent edit on resolvedPath is preserved on retry")
        #expect((claudeAfter["env"] as? [String: Any])?["OTEL_EXPORTER_OTLP_ENDPOINT"] == nil)
        let codexAfter = try String(contentsOf: realCodex, encoding: .utf8)
        #expect(codexAfter.contains("concurrent = 1") && !codexAfter.contains("TokenOverlay"))
        #expect(try String(contentsOf: decoyClaude, encoding: .utf8) == #"{"decoy":true}"#, "decoy symlink target is untouched")
        #expect(try String(contentsOf: decoyCodex, encoding: .utf8) == "decoy = true\n", "decoy symlink target is untouched")

        // Persistent concurrent modification across both attempts aborts without overwriting.
        let persistentHome = try connectedHome()
        var seq = 0
        let aborted = TelemetryUnlink.disconnect(
            claudeSettings: persistentHome.claude,
            codexConfig: persistentHome.codex,
            backupFolder: persistentHome.backups,
            endpoint: endpoint
        ) { resolvedPath in
            seq += 1
            let text = (try? String(contentsOfFile: resolvedPath, encoding: .utf8)) ?? ""
            try? (text + "\n# race-\(seq)\n").write(toFile: resolvedPath, atomically: true, encoding: .utf8)
        }
        #expect(aborted.written.isEmpty && aborted.problems.count == 2)
    }
}
