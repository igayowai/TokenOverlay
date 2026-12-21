import AppKit
import CodexTokenCore

// Check: `TokenOverlay --render-capsules <folder>` draws sample capsules to PNG files and quits
// (the window server hides this menu-bar app's windows from screen captures without permission).
if let flag = CommandLine.arguments.firstIndex(of: "--render-capsules"), flag + 1 < CommandLine.arguments.count {
    let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let samples: [(String, NSAttributedString)] = [
        ("codex", CapsuleText.make([("Codex 주간", 21, false), ("5시간", 4, false), ("컨텍스트", 37, false)])),
        ("claude", CapsuleText.make([("Claude 주간", 74, false), ("5시간", 93, false)])),
        ("claude-nologin", CapsuleText.make([("Claude 주간 —", nil, false)])),
        ("opencode", CapsuleText.make([("Go 주간", 30, false), ("Go 2 주간", 0, false), ("월간", 96, false)])),
    ]
    for (name, text) in samples {
        let view = CapsuleView()
        view.text = text
        let size = view.fittingSize
        let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 40, height: size.height + 20))
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = NSColor(calibratedWhite: 0.96, alpha: 1).cgColor
        view.frame = NSRect(x: 20, y: 10, width: size.width, height: size.height)
        backdrop.addSubview(view)
        guard let rep = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds) else { continue }
        backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }
    exit(0)
}

// Draft: `TokenOverlay --render-pills <file prefix>` draws the menu-bar limit pills to <prefix>-dark.png and
// <prefix>-light.png at this Mac's menu bar height: on top Antigravity's limits read now from its local server (sample
// numbers when it is not running) with sample weeks for Codex 36 %, Claude 29 %, OpenCode 12 % (the Windows probe's),
// below the Windows draft's sample states (30 %, 52 %, 85 %, no reading, 12 %). Reads no keychain item.
if let flag = CommandLine.arguments.firstIndex(of: "--render-pills"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let now = Date()
    final class Box: @unchecked Sendable { var reading: AntigravityQuota.Reading? }
    let box = Box(), done = DispatchSemaphore(value: 0)
    Task.detached { box.reading = await AntigravityQuota.read(); done.signal() }
    done.wait()
    let antigravity = box.reading ?? AntigravityQuota.Reading(fiveHours: .init(left: 0.94, resetsAt: now.addingTimeInterval(3 * 3600)),
                                                              week: .init(left: 0.86, resetsAt: now.addingTimeInterval(4 * 86400)))
    let day: TimeInterval = 86400
    let live = LimitPills.build(antigravity: antigravity,
                                codex: LimitWindow(name: "주간", percent: 36, resetsAt: now.addingTimeInterval(5 * day)),
                                claude: LimitWindow(name: "주간", percent: 29, resetsAt: now.addingTimeInterval(6 * day)),
                                openCode: LimitWindow(name: "월간", percent: 12, resetsAt: now.addingTimeInterval(9 * day)),
                                silkComputeBalance: 9.99, includeSilkCompute: true, now: now)
    var levels = live
    (levels[0].used, levels[0].elapsed) = (0.30, nil)
    (levels[1].used, levels[1].elapsed) = (0.52, 0.40)
    (levels[2].used, levels[2].elapsed) = (0.85, 0.40)
    (levels[3].used, levels[3].elapsed) = (nil, nil)
    (levels[4].used, levels[4].elapsed) = (0.12, 0.71)
    (levels[5].used, levels[5].elapsed, levels[5].text) = (nil, nil, nil)
    let thickness = NSStatusBar.system.thickness
    // Per-service switches (설정 ▸ 메뉴 막대 한도 알약 ▸ …): Codex off, then only Claude and OpenCode on.
    let codexOff = LimitPills.shown(live) { $0 != .codex }
    let twoOn = LimitPills.shown(live) { $0 == .claude || $0 == .openCode }
    LimitPillsImage.renderDraft(rows: [live, levels, codexOff, twoOn], barThickness: thickness, to: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
    let width = LimitPillsImage.layout(live, scale: LimitPillsImage.scale(barThickness: thickness), logo: { AppIcons.pillLogo($0, dark: true) }).width
    print("antigravity", box.reading == nil ? "sample" : "live", "· menu bar", thickness, "pt · pills", Int(width), "pt wide")
    print("top row:", LimitPills.summary(live))
    exit(0)
}

// Draft: `TokenOverlay --render-pills-menu <file prefix>` draws the 메뉴 막대 한도 알약 submenu (MenuToggleRow rows, one
// with the pointer over it) on a menu-like panel to <prefix>-dark.png and <prefix>-light.png. Reads and writes no setting.
if let flag = CommandLine.arguments.firstIndex(of: "--render-pills-menu"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let prefix = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
    for (dark, name) in [(true, "dark"), (false, "light")] {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        appearance.performAsCurrentDrawingAppearance {
            let states: [(String, Bool)] = [("알약 보이기", true)] + LimitPills.services.map { ($0.label, $0.service != .codex) }
            let rows = states.map { MenuToggleRow.item($0.0, on: $0.1) { _ in }.view as! MenuToggleRow }
            let width = (rows.map(\.frame.width).max() ?? 200) + 10
            let separator: CGFloat = 11, pad: CGFloat = 5
            let height = CGFloat(rows.count) * MenuToggleRow.height + separator + 2 * pad
            let panel = NSView(frame: NSRect(x: 0, y: 0, width: width + 24, height: height + 24))
            panel.appearance = appearance
            panel.wantsLayer = true
            panel.layer?.backgroundColor = (dark ? NSColor(calibratedWhite: 0.12, alpha: 1) : NSColor(calibratedWhite: 0.80, alpha: 1)).cgColor
            let box = NSView(frame: NSRect(x: 12, y: 12, width: width, height: height))
            box.wantsLayer = true
            box.layer?.cornerRadius = 8
            box.layer?.backgroundColor = (dark ? NSColor(calibratedWhite: 0.20, alpha: 1) : NSColor(calibratedWhite: 0.97, alpha: 1)).cgColor
            panel.addSubview(box)
            var y = height - pad
            for (index, row) in rows.enumerated() {
                y -= MenuToggleRow.height
                row.frame = NSRect(x: 0, y: y, width: width, height: MenuToggleRow.height)
                box.addSubview(row)
                if index == 0 {
                    y -= separator
                    let line = NSBox(frame: NSRect(x: 10, y: y + separator / 2, width: width - 20, height: 1))
                    line.boxType = .separator
                    box.addSubview(line)
                }
                if index == 2 { row.hovering = true }
            }
            guard let bitmap = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) else { return }
            panel.cacheDisplay(in: panel.bounds, to: bitmap)
            let file = prefix.deletingLastPathComponent().appendingPathComponent(prefix.lastPathComponent + "-\(name).png")
            try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
        }
    }
    exit(0)
}

// Check: `TokenOverlay --render-turn-capsules <folder>` draws the Windows-style turn capsules with made-up numbers.
if let flag = CommandLine.arguments.firstIndex(of: "--render-turn-capsules"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    CapsuleSamples.render(to: URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true))
    exit(0)
}

// Draft/V4: `TokenOverlay --render-m6-monitor <folder>` draws 2× PNGs across all 7 M6 states, 4 capsule shapes,
// 3 scales, Ctrl list with M6 footer (Dark & Light) and writes metrics.json with layout/WCAG AA invariants.
if let flag = CommandLine.arguments.firstIndex(of: "--render-m6-monitor"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    CapsuleSamples.renderM6Monitor(to: URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true))
    exit(0)
}

// Draft: `TokenOverlay --render-edit-draft <file prefix>` draws edit mode (위치·크기 조절…) to <prefix>dark.png and
// <prefix>light.png with made-up numbers (EditDraft).
if let flag = CommandLine.arguments.firstIndex(of: "--render-edit-draft"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    EditDraft.render(prefix: CommandLine.arguments[flag + 1])
    exit(0)
}

// Check: `TokenOverlay --render-live-capsules <folder>` reads the app windows on screen once, as the running app
// would, prints each capsule's shape (status or which numbers are known; never a chat title) and draws it.
if let flag = CommandLine.arguments.firstIndex(of: "--render-live-capsules"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    let feed = CapsuleFeed()
    let (targets, _, _) = CapsuleFeed.targets()
    // Twice: the first poll of a long log may stop at its read slice.
    _ = feed.pollNow(targets)
    let results = feed.pollNow(targets)
    var live: [(name: String, lines: CapsuleLines)] = []
    for app in HostApp.allCases {
        guard let result = results[app] else { print("\(app.rawValue): no window"); continue }
        let p = result.lines
        if let status = p.statusText { print("\(app.rawValue): status \(status)") } else {
            print("\(app.rawValue): \(p.primary.label) \(p.primary.value) · \(p.middle.value) · \(p.secondary.value) \(p.secondary.label) · "
                + "\(p.subLine ?? "-") · \(p.subLine2 ?? "-") · note \(p.subLineLeft ?? "-") · ring \(p.contextFill.map { "\(Int($0 * 100))%" } ?? "-") · workers \(p.workers.count)")
        }
        live.append(("live-\(app.rawValue)", p))
    }
    CapsuleSamples.render(live, to: folder)
    exit(0)
}

// Draft: `TokenOverlay --render-meters <folder> [prefix]` draws sample capsules with the meters off (as now) and on,
// dark and light, plus one with this Mac's live readings and CPU lines (read twice, 2 s apart); prints the live lines.
if let flag = CommandLine.arguments.firstIndex(of: "--render-meters"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let prefix = flag + 2 < CommandLine.arguments.count ? CommandLine.arguments[flag + 2] : "meters-"
    let load = CpuLoad()
    let claudeTitles = ClaudeSessionIndex()
    let codexTitles = CodexThreadTitles()
    let paseoTitles = PaseoAgentTitles()
    let top = CpuTopSampler(claudeTitleOf: { claudeTitles.title(of: $0) },
                            codexTitleOf: { codexTitles.read($0) },
                            paseoAgentOf: { paseoTitles.readInfo($0) })
    _ = load.sample()
    _ = top.sample()
    Thread.sleep(forTimeInterval: CpuTop.every)
    let live = MeterState(cpu: load.sample(), ram: MemoryUse.read(), gpu: GpuUse.read(), rows: top.sample())
    print("live cpu", MeterFormat.percent(live.cpu).map(String.init) ?? "-", "ram", MeterFormat.percent(live.ram).map(String.init) ?? "-",
          "gpu", GpuReading.label(live.gpu))
    for row in live.rows ?? [] { print("  line:", row.text, "· host", row.host ?? "-", "· launcher", row.launcher ?? "-", "· badge", row.sessionBadge) }
    let all = Dictionary(uniqueKeysWithValues: CapsuleSamples.all.map { ($0.name, TurnPresentation.create($0.data)) })
    let samples: [(name: String, lines: CapsuleLines, meters: MeterState)] = [
        ("claude", all["claude"]!, CapsuleSamples.meterSample),
        ("codex-running", all["codex-running"]!, CapsuleSamples.meterSample),
        ("opencode-long-name", all["opencode"]!, CapsuleSamples.meterBadgeSample),
        ("claude-lapsed-short", all["claude-lapsed"]!, CapsuleSamples.meterSample),
        ("waiting", all["waiting"]!, CapsuleSamples.meterSample),
        ("measuring", all["claude"]!, MeterState()),
        ("live-readings", all["claude"]!, live),
    ]
    CapsuleSamples.renderMeters(samples, to: URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true), prefix: prefix)
    exit(0)
}

// Debug: `TokenOverlay --print-claude-cache` prints the shown Claude session's cache facts (no titles, no text).
if CommandLine.arguments.contains("--print-claude-cache") {
    _ = NSApplication.shared
    let (targets, _, _) = CapsuleFeed.targets()
    guard let t = targets.first(where: { $0.app == .claude }) else { print("no claude window"); exit(1) }
    let names = WindowTitles.documentNames(pid: t.pid, windowNumber: t.windowNumber, bounds: t.bounds)
    let source = ClaudeSessionSource()
    var poll = source.poll(documentNames: names, windowName: nil)
    poll = source.poll(documentNames: names, windowName: nil)
    print("names", names.count, "session found", poll.sessionID != nil, "fallback", poll.byFallback, "error", poll.error ?? "-")
    if let s = poll.snapshot {
        print("log bytes", (try? FileManager.default.attributesOfItem(atPath: s.logPath)[.size]) ?? "?", "log age s",
              Int(Date().timeIntervalSince(((try? FileManager.default.attributesOfItem(atPath: s.logPath)[.modificationDate]) as? Date) ?? .distantPast)))
        if let c = s.cache {
            print("cache lastRequest age s", c.lastRequest.map { Int(Date().timeIntervalSince($0)) } ?? -1, "ttl", c.ttlMinutes ?? -1,
                  "compacted", c.compacted, "lastContext", c.lastContext, "remaining", c.remainingMinutes(now: Date()) ?? -999)
        } else { print("cache nil") }
    }
    exit(0)
}

// Check: `TokenOverlay --telemetry-preview <folder>` writes what connecting would make of the two settings files into
// <folder> (the real files are not touched) and prints the states and the safety check.
if let flag = CommandLine.arguments.firstIndex(of: "--telemetry-preview"), flag + 1 < CommandLine.arguments.count {
    let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let claudeURL = TelemetrySetup.claudeSettingsURL()
    let old = try? String(contentsOf: claudeURL, encoding: .utf8)
    let ownership = try? String(contentsOf: TelemetrySetup.claudeOwnershipURL(settings: claudeURL), encoding: .utf8)
    if let change = try? TelemetrySetup.connectClaude(settings: old, ownership: ownership) {
        print("claude now", (try? TelemetrySetup.claudeState(settings: old)).map(\.rawValue) ?? "?", "→", change.state.rawValue,
              "· only env added:", change.settings.map { TelemetryLink.onlyEnvAdded(old: old, new: $0) } ?? true)
        if let text = change.settings { try? Data(text.utf8).write(to: folder.appendingPathComponent("settings.json")) }
        if case .write(let record) = change.ownership { try? Data(record.utf8).write(to: folder.appendingPathComponent("token-overlay.telemetry.json")) }
    } else { print("claude settings not readable") }
    let codexURL = TelemetrySetup.codexConfigURL()
    let config = try? String(contentsOf: codexURL, encoding: .utf8)
    let result = TelemetrySetup.connectCodex(config: config)
    print("codex now", TelemetrySetup.codexState(config: config).rawValue, "→", result.state.rawValue,
          "· append only:", result.config.map { $0.hasPrefix(config ?? "") } ?? true)
    if let text = result.config { try? Data(text.utf8).write(to: folder.appendingPathComponent("config.toml")) }
    exit(0)
}

// Draft: `TokenOverlay --render-codex-corner <file>` draws this Mac's live Codex capsule at the bottom right and at
// the top right under the header (the Codex small-window rule), dark theme.
if let flag = CommandLine.arguments.firstIndex(of: "--render-codex-corner"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let feed = CapsuleFeed()
    let (targets, _, _) = CapsuleFeed.targets()
    _ = feed.pollNow(targets)
    let codex = feed.pollNow(targets)[.codex]?.lines ?? TurnPresentation.create(CapsuleSamples.all.first { $0.data.app == .codex }?.data)
    CapsuleSamples.renderCodexCorner(lines: codex, to: URL(fileURLWithPath: CommandLine.arguments[flag + 1]), theme: .current)
    print("codex capsule drawn")
    exit(0)
}

// Draft: `TokenOverlay --render-adaptive-list <folder>` draws the adaptive Ctrl list cases of OpenAiFreeChecks with
// this Mac's OpenCode Go table three times (as three accounts) and the week lines.
if let flag = CommandLine.arguments.firstIndex(of: "--render-adaptive-list"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let now = Date()
    let go = GoKeys.names().map { name in
        GoTable.build(name: name, reading: GoKeys.read(name).map { OpenCodeGo.fetch(key: $0, now: now) } ?? UsageReading(problem: "키 못 읽음"),
                      checkedAt: now, now: now)
    }
    let table = go.first ?? GoTable.build(name: "OpenCode Go", reading: UsageReading(problem: "조회 실패"), checkedAt: now, now: now)
    var lines = CapsuleSamples.turnList.lines
    lines.historyFooter = "이번주 17(토)~ · PC 35% · 다른 곳 0% · 계정 35%\n초기화 11-14 (토) 20:00 · 2일 18시간 남음"
    guard let list = ListContent.make(lines, go: [table, table, table]) else { exit(1) }
    let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    let cases: [(String, CGRect, NSSize)] = [
        ("maximized", CGRect(x: 0, y: 0, width: 1280, height: 752), NSSize(width: 1280, height: 752)),
        ("top-small", CGRect(x: 800, y: 0, width: 480, height: 200), NSSize(width: 1280, height: 752)),
        ("top-half", CGRect(x: 640, y: 0, width: 640, height: 376), NSSize(width: 1280, height: 752)),
        ("short-screen", CGRect(x: 0, y: 0, width: 1280, height: 400), NSSize(width: 1280, height: 400)),
    ]
    for (name, window, size) in cases {
        CapsuleSamples.renderAdaptive(lines: lines, list: list, window: window, screenSize: size,
                                      to: folder.appendingPathComponent("adaptive-\(name).png"), theme: .dark)
    }
    print("rows", list.rowCount)
    exit(0)
}

// Check: `TokenOverlay --render-lists <folder>` draws the Ctrl list: sample recent turns, and this Mac's live
// capsules with the OpenCode Go tables read now (asks OpenCode once per saved key, as the app does every minute).
if let flag = CommandLine.arguments.firstIndex(of: "--render-lists"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let now = Date()
    let go = GoKeys.names().sorted { GoKeys.number($0) > GoKeys.number($1) }.map { name in
        GoTable.build(name: name, reading: GoKeys.read(name).map { OpenCodeGo.fetch(key: $0, now: now) } ?? UsageReading(problem: "키 못 읽음"),
                      checkedAt: now, now: now)
    }
    var samples = [CapsuleSamples.turnList]
    let feed = CapsuleFeed()
    let (targets, _, _) = CapsuleFeed.targets()
    _ = feed.pollNow(targets)
    for (app, result) in feed.pollNow(targets).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
        if let list = ListContent.make(result.lines, go: go) { samples.append(("list-live-\(app.rawValue)", result.lines, list)) }
    }
    let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    CapsuleSamples.renderList(samples, to: folder)
    if let live = samples.first(where: { $0.name == "list-live-claude" }) ?? samples.first {
        CapsuleSamples.renderPlacement(lines: live.lines, list: live.list, to: folder.appendingPathComponent("placement-dark.png"), theme: .dark)
        CapsuleSamples.renderPlacement(lines: live.lines, list: live.list, to: folder.appendingPathComponent("placement-light.png"), theme: .light)
    }
    print(samples.map(\.name).joined(separator: " "))
    exit(0)
}

// Draft: `TokenOverlay --render-week <folder> [prefix]` draws the week section under Claude's and Codex's Ctrl lists
// (bar, time line with clock, reset line, 경과, Codex's credits, the stale grey), dark and light, from made-up readings
// (asks nothing).
if let flag = CommandLine.arguments.firstIndex(of: "--render-week"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let prefix = flag + 2 < CommandLine.arguments.count ? CommandLine.arguments[flag + 2] : "week-"
    let samples = CapsuleSamples.weekLists(prefix: prefix)
    CapsuleSamples.renderList(samples, to: URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true))
    print(samples.map(\.name).joined(separator: " "))
    exit(0)
}

// Draft: `TokenOverlay --render-sessions <folder> [prefix]` draws Claude's Ctrl list with the "Claude 캐시 세션" rows
// under its recent turns (and empty, and with the week's login line), dark and light, and the "Claude 캐시 세션" window,
// from made-up rows (reads no session, writes no bridge request).
if let flag = CommandLine.arguments.firstIndex(of: "--render-sessions"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let prefix = flag + 2 < CommandLine.arguments.count ? CommandLine.arguments[flag + 2] : "sessions-"
    let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    let samples = CapsuleSamples.sessionLists(prefix: prefix)
    CapsuleSamples.renderList(samples, to: folder)
    CapsuleSamples.renderSessionsWindow(prefix: prefix, to: folder)
    for sample in samples { print(sample.name, "rows", sample.list.rowCount, "sessions from row", sample.list.sessionsTopRow) }
    exit(0)
}

// Draft: `TokenOverlay --render-split <folder> [prefix]` draws the week split by device (phase 8): Claude's and Codex's
// lists and the device manager, from made-up share files run through the real monitors in a temporary folder.
if let flag = CommandLine.arguments.firstIndex(of: "--render-split"), flag + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let prefix = flag + 2 < CommandLine.arguments.count ? CommandLine.arguments[flag + 2] : "split-"
    let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    print(SplitSamples.render(to: folder, prefix: prefix).joined(separator: " "))
    exit(0)
}

// Debug: `TokenOverlay --show-notice` shows one notice through NoticeCenter and quits 6.5 s later. Run as a bare binary
// it has no notification centre, so it takes the same small-panel path as notifications switched off.
if CommandLine.arguments.contains("--show-notice") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let notices = NoticeCenter()
    notices.show("TokenOverlay", "알림 대체 창 시험 · 5초 뒤 사라짐", seconds: 5)
    DispatchQueue.main.asyncAfter(deadline: .now() + 6.5) { exit(0) }
    app.run()
}

// Debug: `TokenOverlay --print-codex-route` says whether the Codex window's document name matches a local Codex chat
// (never prints the title).
if CommandLine.arguments.contains("--print-codex-route") {
    _ = NSApplication.shared
    let (targets, _, _) = CapsuleFeed.targets()
    guard let t = targets.first(where: { $0.app == .codex }) else { print("no codex window"); exit(1) }
    let names = WindowTitles.documentNames(pid: t.pid, windowNumber: t.windowNumber, bounds: t.bounds)
    let titles = CodexThreadTitles()
    let known = CodexStateTitles.read(codexHome: SessionPathResolver.resolveCodexHome()) ?? [:]
    let title = names.first ?? ""
    let folded = { (s: String) in s.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces) }
    print("documents", names.count, "title chars", title.count, "home", CodexThreadTitles.isHomeTitle(title),
          "db chats", known.count, "exact", known.values.filter { $0 == title }.count,
          "folded", known.values.filter { folded($0) == folded(title) }.count,
          "contains", known.values.filter { !title.isEmpty && ($0.contains(title) || title.contains($0)) }.count,
          "resolved", titles.resolveUniqueTitle(title) != nil)
    // Shape only: does the shown title carry an app suffix like " - Codex" / " – ChatGPT"?
    for suffix in [" - Codex", " – Codex", " - ChatGPT", " – ChatGPT", " | Codex"] where title.hasSuffix(suffix) { print("suffix", suffix) }
    exit(0)
}

// Check: `TokenOverlay --print-usage` reads every source once, the way the app does, prints the lines and quits.
// Prints percents and problems only, never a key or token.
// Check: `TokenOverlay --paseo-compact-probe` prints each recent Paseo agent's context and the auto-compaction verdict
// (Windows --paseo-compact-probe); nothing is sent.
if CommandLine.arguments.contains("--paseo-compact-probe") {
    let looks = PaseoCompactor().inspect()
    if looks.isEmpty { print("최근 30분 안에 움직인 Codex·Antigravity·OpenCode 에이전트 없음") }
    for l in looks {
        print("\(l.id) \(l.provider) \(l.status) context \(l.context.map(String.init) ?? "—") compacted \(l.compacted) "
              + "quiet \(l.quietMinutes) min waiting \(l.waiting) due \(l.due)")
    }
    print("CLI \(PaseoCompactor.findCLI() != nil ? "있음" : "없음")")
    exit(0)
}

if CommandLine.arguments.contains("--print-usage") {
    let now = Date()
    func show(_ title: String, _ reading: UsageReading) {
        print("[\(title)]")
        for window in reading.windows { print("  " + UsageFormat.line(window, now: now)) }
        if let problem = reading.problem { print("  " + problem) }
    }
    var codex = UsageReading(problem: CodexRateLimits.appClosed)
    if let cli = CodexRateLimits.findCLI(), let answer = CodexRateLimits.ask(cli: cli, workFolder: UsageStore.workFolder, version: UsageStore.version) {
        codex = CodexRateLimits.parseAnswer(answer)
    }
    show("Codex", codex)
    show("Claude", ClaudeUsage.fetch(now: now))
    let names = GoKeys.names()
    if names.isEmpty { print("[OpenCode Go]\n  저장한 키 없음") }
    for name in names { show(name, GoKeys.read(name).map { OpenCodeGo.fetch(key: $0, now: now) } ?? UsageReading(problem: "키 못 읽음")) }
    print("[Silk Compute]")
    if let resolved = SilkComputeKeys.resolveKey() {
        let reading = SilkCompute.fetch(key: resolved.key, now: now)
        if let balance = reading.balance {
            print("  크레딧 \(SilkCompute.formatBalance(balance)) (\(resolved.source.label))")
            if let remaining = reading.planRemaining {
                let resetText = reading.planResetsAt.map { " · \(SilkCompute.formatResetDate($0)) 초기화" } ?? ""
                print("  플랜 잔액 \(SilkCompute.formatBalance(remaining))\(resetText)")
            }
        }
        if let problem = reading.problem {
            print("  \(problem) (\(resolved.source.label))")
        }
    } else {
        print("  설정된 키 없음")
    }
    exit(0)
}

// Check: `TokenOverlay --keychain-check` saves a made-up Go key under a throwaway name, reads it back, asks
// OpenCode with it (expects "키가 맞지 않음"), deletes it and prints PASS/FAIL lines.
if CommandLine.arguments.contains("--keychain-check") {
    let name = "TokenOverlay 검사용 \(UUID().uuidString.prefix(8))"
    let fake = "sk-tokenoverlay-check-not-a-key"
    let saved = GoKeys.save(name, key: fake)
    let listed = GoKeys.names().contains(name)
    let readBack = GoKeys.read(name) == fake
    let answer = OpenCodeGo.fetch(key: fake).problem ?? "숫자가 옴"
    let deleted = GoKeys.delete(name) && !GoKeys.names().contains(name)
    print("save \(saved ? "PASS" : "FAIL") · list \(listed ? "PASS" : "FAIL") · read \(readBack ? "PASS" : "FAIL") · delete \(deleted ? "PASS" : "FAIL")")
    print("fake key answer: \(answer)")
    exit(saved && listed && readBack && deleted ? 0 : 1)
}

// `TokenOverlay --import-go-key "<name>"` stores the Go key read from standard input in the keychain and quits.
// For moving keys from the Windows PC over ssh without writing them to a file or a command line; never prints the key.
if let flag = CommandLine.arguments.firstIndex(of: "--import-go-key") {
    let name = flag + 1 < CommandLine.arguments.count ? CommandLine.arguments[flag + 1] : ""
    guard name.hasPrefix("OpenCode Go") else { print("이름은 'OpenCode Go' 로 시작해야 함"); exit(2) }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let key = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{FEFF}"]))
    guard GoKeys.looksLikeKey(key) else {
        print("\(name): 받은 키 모양이 이상함(길이 \(key.count)) · 저장 안 함"); exit(3)
    }
    // An ssh session may not use the login keychain (-25308): then the running app saves it from the logged-in
    // session. --via-app goes there straight away (for checking that path).
    var status: OSStatus = errSecInteractionNotAllowed
    if !CommandLine.arguments.contains("--via-app") { status = GoKeys.saveStatus(name, key: key) }
    var via = ""
    if status == errSecInteractionNotAllowed {
        guard let answer = ImportSocket.send(name: name, key: key) else {
            print("\(name): 키체인이 이 세션을 거절했고(OSStatus -25308) 실행 중인 TokenOverlay 앱도 없음 · 맥에서 앱을 켠 뒤 다시"); exit(5)
        }
        status = answer
        via = " · 실행 중인 앱이 저장"
    }
    guard status == errSecSuccess else { print("\(name): 키체인 저장 실패 (OSStatus \(status))"); exit(4) }
    let check = OpenCodeGo.fetch(key: key)
    // "[saved]" is the ASCII marker the Windows script looks for: Windows ssh's own exit code is not reliable there.
    print("\(name): 키체인 저장됨 (길이 \(key.count)\(via)) · 조회: " + (check.window("주간").map { "주간 \($0.percent)%" } ?? check.problem ?? "?") + " [saved]")
    exit(0)
}

// Check: `TokenOverlay --print-titles` prints, per tracked app, whether its front window was found and the length of
// its title (not the title itself: it can be a chat name), then quits.
if CommandLine.arguments.contains("--print-titles") {
    print("accessibility trusted: \(WindowTitles.trusted)")
    let ids = Set(HostApp.allCases.map(\.bundleID))
    let (targets, _) = WindowTracker.snapshot(bundleIDs: ids, ownPID: ProcessInfo.processInfo.processIdentifier)
    for app in HostApp.allCases {
        guard let target = targets[app.bundleID],
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first?.processIdentifier
        else { print("\(app.rawValue): no window"); continue }
        let title = WindowTitles.title(pid: pid, bounds: target.bounds)
        print("\(app.rawValue): window \(Int(target.bounds.width))x\(Int(target.bounds.height)), title " + (title.map { "\($0.count) chars" } ?? "none"))
    }
    exit(0)
}

// Debug: `TokenOverlay --print-claude-panes` prints the Claude window's split-view structure (frames and counts only).
if CommandLine.arguments.contains("--print-claude-panes") {
    _ = NSApplication.shared
    PaneProbe.run()
    exit(0)
}

let application = NSApplication.shared
let applicationDelegate = AppDelegate()

application.setActivationPolicy(.accessory)
application.delegate = applicationDelegate
application.run()
