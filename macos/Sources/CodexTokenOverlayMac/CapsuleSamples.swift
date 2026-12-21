import AppKit
import CodexTokenCore

/// Sample capsules for `--render-turn-capsules <folder>`: the draft images shown before a look change is installed
/// (PC rule: visual changes get a draft first, installed after "적용해"). Made-up numbers only.
enum CapsuleSamples {
    static func turn(total: Int64, output: Int64, seconds: Double, model: Double?, pure: Double?, fast: String = "off",
                     running: Bool = false) -> TurnStatistics {
        var t = TurnStatistics(turnID: "t", input: total - output, output: output, cached: (total - output) * 9 / 10,
                               seconds: seconds, state: "완료", running: running, problem: nil)
        t.fastMode = fast
        if let model { t.modelSeconds = Double(output) / model; t.modelRequests = 6 }
        if let pure { t.pureSeconds = Double(output) / pure }
        return t
    }

    static var all: [(name: String, data: CapsuleData)] {
        var claude = CapsuleData(app: .claude, threadID: "s1")
        claude.turn = turn(total: 48_260_000, output: 4_433, seconds: 62, model: 68.10, pure: 175.00)
        claude.cacheNote = "캐시 42분 남음"
        claude.cacheBar = CacheBar(fill: 42.0 / 60, level: .fresh)
        claude.contextFill = 0.18
        claude.ringNote = "Opus 5.5\n1M\n(high)"

        var claudeWorker = claude
        claudeWorker.cacheNote = "캐시 12분 남음"
        claudeWorker.cacheBar = CacheBar(fill: 12.0 / 60, level: .soon)
        claudeWorker.cacheAlert = true
        claudeWorker.workers = [
            WorkerLine(label: "DeepSeek V4.1 Flash", rate: "141.07 TPS"),
            WorkerLine(label: "openrouter", rate: "모델 120.00 TPS"),
            WorkerLine(label: "", rate: "생성 180.20 TPS"),
            WorkerLine(label: "", rate: "캐시히트 99.1%"),
        ]

        var codex = CapsuleData(app: .codex, threadID: "019a")
        codex.turn = turn(total: 2_071_000, output: 9_820, seconds: 137, model: 92.40, pure: nil, fast: "on", running: true)
        codex.contextFill = 0.62
        codex.ringNote = "GPT-5.5\n압축 좋음\n(high)"
        codex.ringNoteAlert = true

        var lapsed = CapsuleData(app: .claude, threadID: "s2")
        lapsed.turn = turn(total: 4_800, output: 1_210, seconds: 12, model: nil, pure: nil)
        lapsed.cacheNote = "캐시 만료 109.0k"
        lapsed.cacheAlert = true
        lapsed.contextFill = 0.27
        lapsed.ringNote = "Sonnet 5.5\n400K"

        var openCode = CapsuleData(app: .openCode, threadID: "o1")
        openCode.turn = turn(total: 351_000, output: 3_020, seconds: 48, model: 71.5, pure: 100.67)
        openCode.contextFill = 0.91
        openCode.ringNote = "Deepseek V4.1 Flash\n128K"

        var paseo = CapsuleData(app: .paseo, threadID: "conv-1")
        paseo.turn = turn(total: 812_000, output: 6_140, seconds: 95, model: 88.3, pure: nil)
        paseo.contextFill = 0.41
        paseo.ringNote = "Gemini 4 Neon\n1M\n(high)"

        var waiting = CapsuleData(app: .codex, threadID: "")
        waiting.status = TurnPresentation.routeWaitingStatus
        // The Claude window whose chat is not found: the short status only (user, 2026-12-05: "가로로 왤캐 길어져").
        var claudeWaiting = CapsuleData(app: .claude, threadID: "")
        claudeWaiting.status = TurnPresentation.waitingStatus(chatID: nil)

        return [("claude", claude), ("claude-worker", claudeWorker), ("codex-running", codex), ("claude-lapsed", lapsed),
                ("opencode", openCode), ("paseo", paseo), ("waiting", waiting), ("claude-waiting", claudeWaiting)]
    }

    /// Draws every sample in the dark and the light theme on a window-like backdrop and writes PNGs (2× pixels).
    static func render(to folder: URL) {
        render(all.map { ($0.name, TurnPresentation.create($0.data)) }, to: folder)
    }

    static func render(_ samples: [(name: String, lines: CapsuleLines)], to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (themeName, theme, backdropWhite) in [("dark", CapsuleTheme.dark, 0.16), ("light", CapsuleTheme.light, 0.86)] {
            for sample in samples {
                let view = TurnCapsuleView()
                view.theme = theme
                view.icon = AppIcons.icon(sample.lines.app)
                view.lines = sample.lines
                let size = view.fittingSize
                let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 40, height: size.height + 30))
                backdrop.wantsLayer = true
                backdrop.layer?.backgroundColor = NSColor(calibratedWhite: backdropWhite, alpha: 1).cgColor
                view.frame = NSRect(x: 20, y: 15, width: size.width, height: size.height)
                backdrop.addSubview(view)
                let scale: CGFloat = 2
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(backdrop.bounds.width * scale),
                                                 pixelsHigh: Int(backdrop.bounds.height * scale), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0) else { continue }
                rep.size = backdrop.bounds.size
                backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent("\(sample.name)-\(themeName).png"))
            }
        }
    }

    /// The capsule with its Ctrl list under it (gap 6, centred), as the app places them, in both themes.
    static func renderList(_ samples: [(name: String, lines: CapsuleLines, list: ListContent)], to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (themeName, theme, backdropWhite) in [("dark", CapsuleTheme.dark, 0.16), ("light", CapsuleTheme.light, 0.86)] {
            for sample in samples {
                let capsule = TurnCapsuleView()
                capsule.theme = theme
                capsule.icon = AppIcons.icon(sample.lines.app)
                capsule.lines = sample.lines
                let list = ListView()
                list.theme = theme
                list.content = sample.list
                let cs = capsule.fittingSize, ls = list.fittingSize
                let width = max(cs.width, ls.width) + 40
                let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: width, height: cs.height + 6 + ls.height + 30))
                backdrop.wantsLayer = true
                backdrop.layer?.backgroundColor = NSColor(calibratedWhite: backdropWhite, alpha: 1).cgColor
                let capsuleRect = capsule.layout.capsule
                capsule.frame = NSRect(x: (width - capsuleRect.width) / 2 - capsuleRect.minX, y: ls.height + 6 + 15, width: cs.width, height: cs.height)
                list.frame = NSRect(x: (width - ls.width) / 2, y: 15, width: ls.width, height: ls.height)
                backdrop.addSubview(capsule)
                backdrop.addSubview(list)
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(backdrop.bounds.width * 2),
                                                 pixelsHigh: Int(backdrop.bounds.height * 2), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0) else { continue }
                rep.size = backdrop.bounds.size
                backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent("\(sample.name)-\(themeName).png"))
            }
        }
    }

    /// The week section under Claude's and Codex's lists, its lines made by `WeeklyLines.footer` from made-up readings
    /// (reset 4 days 3 hours from now): Claude 38 %, Codex 55 % with 2 reset credits, Claude stale (47 %, last read
    /// 2 hours ago, login run out), and a Windows-style split line (phase 8) to show the dots.
    static func weekLists(prefix: String, now: Date = Date()) -> [(name: String, lines: CapsuleLines, list: ListContent)] {
        let reset = Date(timeIntervalSince1970: ((now.timeIntervalSince1970 + 4 * 86400 + 3 * 3600) / 3600).rounded(.down) * 3600)
        func reading(_ percent: Int, problem: String? = nil, readAt: Date? = nil) -> UsageReading {
            UsageReading(windows: [LimitWindow(name: "주간", percent: percent, resetsAt: reset)], problem: problem, readAt: readAt ?? now)
        }
        let claude = turnList.lines
        var codexData = all.first { $0.data.app == .codex }!.data
        var turns: [TurnStatistics] = []
        for (total, output, seconds) in [(4_720_000 as Int64, 9_820 as Int64, 251.0), (1_204_000, 3_310, 88), (388_000, 1_020, 31)] {
            var t = turn(total: total, output: output, seconds: seconds, model: 92.4, pure: nil)
            t.model = "gpt-5.5"
            turns.append(t)
        }
        codexData.turn = turns[0]
        codexData.history = TurnHistory(turns: turns)
        codexData.historyFooter = "세션 캐시 읽기 96%"
        let codex = TurnPresentation.create(codexData)
        let week = { (lines: CapsuleLines, footer: String?) in ListContent.make(lines, go: [], week: footer)! }
        let split = "이번주 \(WeeklySplit.since(reset.addingTimeInterval(-7 * 86400)))~ · PC 31% · LAPTOP-1 6% · @친구1 5% · 다른 곳 3% · 계정 45%\n"
            + WeeklyLines.resetLine(reset, now: now)
        return [
            ("\(prefix)claude", claude, week(claude, WeeklyLines.footer(reading(38), staleWhenFailing: true, now: now))),
            ("\(prefix)codex", codex, week(codex, WeeklyLines.footer(reading(55), credits: 2, staleWhenFailing: false, now: now))),
            ("\(prefix)claude-stale", claude, week(claude, WeeklyLines.footer(reading(47, problem: ClaudeUsage.expired, readAt: now.addingTimeInterval(-7200)),
                                                                              staleWhenFailing: true, now: now))),
            ("\(prefix)split-phase8", claude, week(claude, split)),
        ]
    }

    /// Recent turns as the list shows them without a Go key.
    static var turnList: (name: String, lines: CapsuleLines, list: ListContent) {
        var data = all[0].data
        var turns: [TurnStatistics] = []
        for (i, (total, output, seconds, model)) in [(48_260_000 as Int64, 4_433 as Int64, 62.0, "claude-opus-5-5"),
                                                    (2_940_000, 12_010, 698, "claude-opus-5-5"),
                                                    (351_000, 3_020, 181, "claude-sonnet-5-5"),
                                                    (207_000, 980, 9, "claude-opus-5-5"),
                                                    (4_800, 1_210, 12, "claude-haiku-5-5")].enumerated() {
            var t = turn(total: total, output: output, seconds: seconds, model: 70 + Double(i) * 9, pure: nil, fast: i == 1 ? "on" : "off")
            t.model = model
            t.restored = i == 2
            turns.append(t)
        }
        data.history = TurnHistory(turns: turns)
        data.historyFooter = "캐시 유지 · 47분 남음 · 세션 캐시 읽기 50%"
        let lines = TurnPresentation.create(data)
        return ("list-turns", lines, ListContent.make(lines, go: [])!)
    }

    /// A window-sized mock with the capsule at Windows' default place (inside, bottom right, 18 pt in): collapsed with
    /// its ring, and with the Ctrl list open above it (ring left out, capsule in the same place).
    static func renderPlacement(lines: CapsuleLines, list: ListContent, to file: URL, theme: CapsuleTheme) {
        let win = NSSize(width: 1000, height: 640)
        let pair = NSView(frame: NSRect(x: 0, y: 0, width: win.width * 2 + 60, height: win.height + 40))
        pair.wantsLayer = true
        pair.layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 1).cgColor
        for (index, open) in [false, true].enumerated() {
            let window = NSView(frame: NSRect(x: 20 + CGFloat(index) * (win.width + 20), y: 20, width: win.width, height: win.height))
            window.wantsLayer = true
            window.layer?.cornerRadius = 10
            window.layer?.backgroundColor = (theme.background == CapsuleTheme.light.background
                ? NSColor(calibratedWhite: 0.98, alpha: 1) : NSColor(calibratedWhite: 0.11, alpha: 1)).cgColor
            let bar = NSView(frame: NSRect(x: 0, y: win.height - 40, width: win.width, height: 40))
            bar.wantsLayer = true
            bar.layer?.backgroundColor = NSColor(calibratedWhite: theme.background == CapsuleTheme.light.background ? 0.9 : 0.17, alpha: 1).cgColor
            window.addSubview(bar)
            let capsule = TurnCapsuleView()
            capsule.theme = theme
            capsule.icon = AppIcons.icon(lines.app)
            var shown = lines
            if open { shown.contextFill = nil; shown.ringNote = nil }
            capsule.lines = shown
            let c = capsule.layout.capsule
            let capX = win.width - 18 - c.width, capY: CGFloat = 18
            capsule.frame = NSRect(x: capX - c.minX, y: capY, width: capsule.fittingSize.width, height: capsule.fittingSize.height)
            window.addSubview(capsule)
            if open {
                let listView = ListView()
                listView.theme = theme
                listView.content = list
                let ls = listView.fittingSize
                listView.frame = NSRect(x: capX + c.width - max(ls.width, c.width), y: capY + c.height + 6, width: ls.width, height: ls.height)
                window.addSubview(listView)
            }
            pair.addSubview(window)
        }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pair.bounds.width), pixelsHigh: Int(pair.bounds.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = pair.bounds.size
        pair.cacheDisplay(in: pair.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }

    /// The meters' draft readings (the Windows draft's: CPU 25 %, memory 54 %, GPU 34 %) and CPU lines like the
    /// user's screen (made-up titles; launchers drawn by the installed apps' own icons).
    static let meterSample = MeterState(cpu: 0.25, ram: 0.54, gpu: GpuReading(use: 34), rows: [
        CpuTop.TopRow("48% Paseo Antigravity SECS 2R", host: HostApp.paseo.bundleID,
                      launcher: HostApp.antigravity.bundleID, programIcon: .builtIn(.python), named: true),
        CpuTop.TopRow("13% GPT 빌드 확인", launcher: HostApp.codex.bundleID, programIcon: .builtIn(.rust), named: true),
    ])
    static let meterBadgeSample = MeterState(cpu: 0.87, ram: 0.95, gpu: GpuReading(use: 100), rows: [
        CpuTop.TopRow("48% OpenCode 토큰 오버레이", launcher: HostApp.openCode.bundleID,
                      programIcon: .builtIn(.swift), named: true, sessionBadge: true),
        CpuTop.TopRow("5% Claude · 앱", launcher: HostApp.claude.bundleID),
    ])
    static let meterFourRowSample = MeterState(cpu: 0.72, ram: 0.64, gpu: GpuReading(use: 28), rows: [
        CpuTop.TopRow("28% Paseo Antigravity SECS 2R P0+P1 Rust 엔진",
                      host: HostApp.paseo.bundleID, launcher: HostApp.antigravity.bundleID,
                      programIcon: .builtIn(.rust), named: true),
        CpuTop.TopRow("18% Google Chrome", programIcon: .app("/Applications/Google Chrome.app")),
        CpuTop.TopRow("12% python3.15", programIcon: .builtIn(.python)),
        CpuTop.TopRow("8% Spotlight", programIcon: .builtIn(.spotlight)),
    ])

    /// Draft for the meters (`--render-meters`): each capsule with the meters off (as now) and on, in both themes,
    /// on a window-like backdrop; PNGs named `<prefix><name>-<off|on>-<dark|light>.png` (2× pixels).
    static func renderMeters(_ samples: [(name: String, lines: CapsuleLines, meters: MeterState)], to folder: URL, prefix: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (themeName, theme, backdropWhite) in [("dark", CapsuleTheme.dark, 0.16), ("light", CapsuleTheme.light, 0.86)] {
            let extra = samples.first.map { [(name: "program-icons", lines: $0.lines, meters: meterFourRowSample)] } ?? []
            for sample in samples + extra {
                for on in [false, true] {
                    let view = TurnCapsuleView()
                    view.theme = theme
                    view.icon = AppIcons.icon(sample.lines.app)
                    var lines = sample.lines
                    lines.cpuMeter = on
                    lines.cpuTopRowCount = on ? sample.meters.visibleTopRowCount : 0
                    view.lines = lines
                    view.meters = sample.meters
                    let size = view.fittingSize
                    let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 40, height: size.height + 30))
                    backdrop.wantsLayer = true
                    backdrop.layer?.backgroundColor = NSColor(calibratedWhite: backdropWhite, alpha: 1).cgColor
                    view.frame = NSRect(x: 20, y: 15, width: size.width, height: size.height)
                    backdrop.addSubview(view)
                    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(backdrop.bounds.width * 2),
                                                     pixelsHigh: Int(backdrop.bounds.height * 2), bitsPerSample: 8,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0) else { continue }
                    rep.size = backdrop.bounds.size
                    backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: folder.appendingPathComponent("\(prefix)\(sample.name)-\(on ? "on" : "off")-\(themeName).png"))
                }
            }
        }
    }

    /// Draft for the Codex small-window rule: this Mac's Codex window (1280x820, not maximized) with the capsule at the
    /// bottom right as now, and at the top right under the header row (92 pt down, Windows CodexHeaderOffsetDip).
    static func renderCodexCorner(lines: CapsuleLines, to file: URL, theme: CapsuleTheme) {
        let win = NSSize(width: 1280, height: 820)
        let pair = NSView(frame: NSRect(x: 0, y: 0, width: win.width * 2 + 60, height: win.height + 80))
        pair.wantsLayer = true
        pair.layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 1).cgColor
        let light = theme.background == CapsuleTheme.light.background
        func box(_ frame: NSRect, _ white: CGFloat, radius: CGFloat = 0) -> NSView {
            let v = NSView(frame: frame)
            v.wantsLayer = true
            v.layer?.cornerRadius = radius
            v.layer?.backgroundColor = NSColor(calibratedWhite: white, alpha: 1).cgColor
            return v
        }
        for (index, top) in [false, true].enumerated() {
            let x0 = 20 + CGFloat(index) * (win.width + 20)
            let label = NSTextField(labelWithString: top ? "바뀜: 창 안 오른쪽 위 (헤더 아래 92)" : "지금: 창 안 오른쪽 아래")
            label.font = .systemFont(ofSize: 26, weight: .semibold)
            label.textColor = .white
            label.frame = NSRect(x: x0, y: win.height + 30, width: win.width, height: 36)
            pair.addSubview(label)
            let window = box(NSRect(x: x0, y: 20, width: win.width, height: win.height), light ? 0.98 : 0.11, radius: 10)
            window.addSubview(box(NSRect(x: 0, y: 0, width: 260, height: win.height), light ? 0.93 : 0.15))
            window.addSubview(box(NSRect(x: 260, y: win.height - 52, width: win.width - 260, height: 52), light ? 0.95 : 0.13))
            window.addSubview(box(NSRect(x: 300, y: 24, width: win.width - 340, height: 120), light ? 0.9 : 0.2, radius: 18))
            let capsule = TurnCapsuleView()
            capsule.theme = theme
            capsule.icon = AppIcons.icon(lines.app)
            capsule.lines = lines
            let c = capsule.layout.capsule
            let size = capsule.fittingSize
            let capX = win.width - 18 - c.width
            // The view is flipped: its bottom is the capsule's bottom, its top the ring's top.
            let y = top ? win.height - 92 - size.height : 18
            capsule.frame = NSRect(x: capX - c.minX, y: y, width: size.width, height: size.height)
            window.addSubview(capsule)
            pair.addSubview(window)
        }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pair.bounds.width), pixelsHigh: Int(pair.bounds.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = pair.bounds.size
        pair.cacheDisplay(in: pair.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }

    /// Draft for the adaptive Ctrl list (Windows OpenAiFreeChecks adaptive cases): a 1280x752 screen with a host window,
    /// its capsule at the bottom right and the list where ListFit puts it.
    static func renderAdaptive(lines: CapsuleLines, list: ListContent, window top: CGRect, screenSize: NSSize, to file: URL, theme: CapsuleTheme) {
        let screen = NSView(frame: NSRect(origin: .zero, size: screenSize))
        screen.wantsLayer = true
        screen.layer?.backgroundColor = NSColor(calibratedWhite: 0.45, alpha: 1).cgColor
        let light = theme.background == CapsuleTheme.light.background
        let win = NSRect(x: top.minX, y: screenSize.height - top.maxY, width: top.width, height: top.height)
        let host = NSView(frame: win)
        host.wantsLayer = true
        host.layer?.cornerRadius = 10
        host.layer?.backgroundColor = NSColor(calibratedWhite: light ? 0.98 : 0.11, alpha: 1).cgColor
        screen.addSubview(host)
        let capsule = TurnCapsuleView()
        capsule.theme = theme
        capsule.icon = AppIcons.icon(lines.app)
        var shown = lines
        shown.contextFill = nil; shown.ringNote = nil
        capsule.lines = shown
        let c = capsule.layout.capsule
        let size = capsule.fittingSize
        let capFrame = NSRect(x: win.maxX - 18 - c.width, y: win.minY + 18, width: c.width, height: c.height)
        let listView = ListView()
        listView.theme = theme
        listView.content = list
        let natural = listView.fittingSize
        if let fit = ListFit.place(capsule: capFrame, screen: NSRect(origin: .zero, size: screenSize), rows: list.rowCount, up: true,
                                   width: { (natural.width * CGFloat($0) / 100).rounded(.up) }) {
            if !fit.capsuleHidden {
                capsule.frame = NSRect(x: capFrame.minX - c.minX, y: capFrame.minY - (size.height - c.maxY), width: size.width, height: size.height)
                screen.addSubview(capsule)
            }
            listView.rowHeight = fit.rowHeight * 100 / CGFloat(fit.scale)
            listView.frame = fit.frame
            listView.setBoundsSize(NSSize(width: fit.frame.width * 100 / CGFloat(fit.scale), height: fit.frame.height * 100 / CGFloat(fit.scale)))
            screen.addSubview(listView)
            let note = NSTextField(labelWithString: "\(fit.capsuleHidden ? "목록만" : (fit.up ? "위로" : "아래로")) · 글자 \(fit.scale)% · 줄 \(Int(fit.rowHeight))")
            note.font = .systemFont(ofSize: 18, weight: .semibold)
            note.textColor = .white
            note.frame = NSRect(x: 12, y: screenSize.height - 34, width: 600, height: 26)
            screen.addSubview(note)
        }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(screenSize.width), pixelsHigh: Int(screenSize.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = screenSize
        screen.cacheDisplay(in: screen.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }

    // MARK: - V4 M6 Local Compute Monitor Offscreen Renderer

    static let m6SampleStates: [(name: String, snapshot: M6MonitorSnapshot)] = [
        ("idle", M6MonitorSnapshot(
            severity: .normal, symbol: "●",
            row1Left: "M6  0/12w", row1Right: "L2.5", row1RightAlert: false,
            row2Left: "조율 14회 · 회귀 0", row2LeftAlert: false,
            row2Right: "SSD 63G", row2RightAlert: false,
            load1: 2.5, logicalCores: 12, loadSeverity: .normal,
            listDetailLines: [
                "1h Paseo 추정 · 셸 24 · m6조율 8 · 회귀 0 (j12:0 grep:0 find:0 tmp:0)",
                "disk0 쓰기 0.4MB/s · disk4 USB 10G 쓰기 1.8MB/s 0.3ms · sccache 대기/미확인",
                "가용 RAM 16.4G · 압박 정상 · 참고 QoS bg 0% · ptime 12ms · run 4ms",
            ]
        )),
        ("active", M6MonitorSnapshot(
            severity: .active, symbol: "◆",
            row1Left: "M6  8/12w (3)", row1Right: "L6.2", row1RightAlert: false,
            row2Left: "re·search · 회귀 0", row2LeftAlert: false,
            row2Right: "SSD 63G", row2RightAlert: false,
            load1: 6.2, logicalCores: 12, loadSeverity: .normal,
            listDetailLines: [
                "1h Paseo 추정 · 셸 31 · m6조율 14 · 회귀 0 (j12:0 grep:0 find:0 tmp:0)",
                "disk0 쓰기 0.6MB/s · disk4 USB 10G 쓰기 42.1MB/s 0.9ms · sccache 실행중",
                "가용 RAM 14.2G · 압박 정상 · 참고 QoS bg 2% · ptime 185ms · run 44ms",
            ]
        )),
        ("warning", M6MonitorSnapshot(
            severity: .warning, symbol: "▲",
            row1Left: "M6  4/12w (1)", row1Right: "L10.8!", row1RightAlert: true,
            row2Left: "⚠ 고정 -j12 · 회귀 3", row2LeftAlert: true,
            row2Right: "SSD 63G +82M", row2RightAlert: true,
            load1: 10.8, logicalCores: 12, loadSeverity: .warning, ssdSeverity: .warning,
            listDetailLines: [
                "1h Paseo 추정 · 셸 40 · m6조율 9 · 회귀 3 (j12:1 grep:1 find:0 tmp:1) · 반복읽기 2",
                "disk0 쓰기 18.4MB/s · disk4 USB 10G 쓰기 12.0MB/s 1.1ms · sccache 대기/미확인",
                "가용 RAM 9.8G · 압박 주의 · 참고 QoS bg 8% · ptime 340ms · run 120ms",
            ]
        )),
        ("critical", M6MonitorSnapshot(
            severity: .critical, symbol: "■",
            row1Left: "M6 10/12w (3)", row1Right: "L14.2!", row1RightAlert: true,
            row2Left: "⚠ 스왑↑ · 회귀 2", row2LeftAlert: true,
            row2Right: "SSD 12G +240M", row2RightAlert: true,
            load1: 14.2, logicalCores: 12, loadSeverity: .critical, ssdSeverity: .critical,
            listDetailLines: [
                "1h Paseo 추정 · 셸 52 · m6조율 11 · 회귀 2 (j12:1 grep:0 find:0 tmp:1) · 대형출력 3",
                "disk0 쓰기 64.2MB/s · disk4 USB 10G 쓰기 9.5MB/s 2.4ms · sccache 실행중",
                "가용 RAM 2.4G · 압박 위험 · 참고 QoS bg 14% · ptime 620ms · run 410ms",
            ]
        )),
        ("unknown", M6MonitorSnapshot(
            severity: .unknown, symbol: "?",
            row1Left: "M6  —/12w", row1Right: "L—", row1RightAlert: false,
            row2Left: "감사 미확인", row2LeftAlert: false,
            row2Right: "SSD 미확인", row2RightAlert: false,
            load1: nil, logicalCores: 12, loadSeverity: .unknown,
            listDetailLines: [
                "1h Paseo 추정 · 미확인 (paseo.db 읽기 대기)",
                "디스크·캐시 · 미확인",
                "RAM 미확인 · 참고 QoS 미확인",
            ]
        )),
        ("tb40g", M6MonitorSnapshot(
            severity: .normal, symbol: "●",
            row1Left: "M6  0/12w", row1Right: "L1.8", row1RightAlert: false,
            row2Left: "조율 28회 · 회귀 0", row2LeftAlert: false,
            row2Right: "SSD 63G", row2RightAlert: false,
            load1: 1.8, logicalCores: 12, loadSeverity: .normal,
            listDetailLines: [
                "1h Paseo 추정 · 셸 35 · m6조율 28 · 회귀 0 (j12:0 grep:0 find:0 tmp:0)",
                "disk0 쓰기 0.2MB/s · disk4 TB 40G 쓰기 185.0MB/s 0.2ms · sccache 실행중",
                "가용 RAM 18.6G · 압박 정상 · 참고 QoS bg 0% · ptime 9ms · run 2ms",
            ]
        )),
        ("unmounted", M6MonitorSnapshot(
            severity: .critical, symbol: "■",
            row1Left: "M6  2/12w (1)", row1Right: "L3.4", row1RightAlert: false,
            row2Left: "⚠ 외장 해제 · /tmp 폴백", row2LeftAlert: true,
            row2Right: "SSD 63G", row2RightAlert: false,
            load1: 3.4, logicalCores: 12, loadSeverity: .normal,
            listDetailLines: [
                "1h Paseo 추정 · 셸 18 · m6조율 5 · 회귀 1 (j12:0 grep:0 find:0 tmp:1)",
                "disk0 쓰기 22.0MB/s · 외장 해제됨 · sccache 설정 확인",
                "가용 RAM 15.1G · 압박 정상 · 참고 QoS bg 1% · ptime 30ms · run 10ms",
            ]
        )),
    ]

    /// Renders all V4 M6 monitor PNGs (2× retina) and writes `metrics.json` with layout invariants & WCAG AA contrast ratios.
    static func renderM6Monitor(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, TurnPresentation.create($0.data)) })

        var paseoMetersOn = byName["paseo"]!
        paseoMetersOn.cpuMeter = true
        paseoMetersOn.cpuTopRowCount = meterSample.visibleTopRowCount
        var paseoMetersOff = byName["paseo"]!
        paseoMetersOff.cpuMeter = false
        var claudeWorker = byName["claude-worker"]!
        claudeWorker.cpuMeter = false
        var waitingNarrow = byName["waiting"]!
        waitingNarrow.cpuMeter = false

        let shapes: [(name: String, base: CapsuleLines)] = [
            ("paseo-meters-on", paseoMetersOn),
            ("paseo-meters-off", paseoMetersOff),
            ("claude-worker", claudeWorker),
            ("waiting-narrow", waitingNarrow),
        ]

        func renderView(_ view: NSView, scale: CGFloat = 2, backdropWhite: CGFloat, to file: URL) {
            let size = view.frame.size
            let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 40, height: size.height + 30))
            backdrop.wantsLayer = true
            backdrop.layer?.backgroundColor = NSColor(calibratedWhite: backdropWhite, alpha: 1).cgColor
            view.frame = NSRect(x: 20, y: 15, width: size.width, height: size.height)
            backdrop.addSubview(view)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                             pixelsWide: Int(ceil(backdrop.bounds.width * scale)),
                                             pixelsHigh: Int(ceil(backdrop.bounds.height * scale)),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = backdrop.bounds.size
            backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: file)
        }

        var shapeReports: [String: Any] = [:]
        var pngCount = 0

        for shape in shapes {
            var baseOff = shape.base
            baseOff.m6Monitor = false
            let offLayout = CapsuleLayout.measure(baseOff)

            var onLines = shape.base
            onLines.m6Monitor = true
            var stateWidths: [CGFloat] = []
            var stateHeights: [CGFloat] = []
            var stateEntries: [[String: Any]] = []

            for (themeName, theme, backdropWhite) in [("dark", CapsuleTheme.dark, 0.16), ("light", CapsuleTheme.light, 0.86)] {
                for state in m6SampleStates {
                    let view = TurnCapsuleView()
                    view.theme = theme
                    view.icon = AppIcons.icon(onLines.app)
                    view.meters = meterSample
                    view.lines = onLines
                    view.localCompute = state.snapshot
                    let size = view.fittingSize
                    view.frame = NSRect(origin: .zero, size: size)
                    let file = folder.appendingPathComponent("\(shape.name)-\(state.name)-\(themeName).png")
                    renderView(view, scale: 2, backdropWhite: backdropWhite, to: file)
                    pngCount += 1

                    if themeName == "dark" {
                        let layout = view.layout
                        stateWidths.append(layout.capsule.width)
                        stateHeights.append(layout.capsule.height)
                        stateEntries.append([
                            "state": state.name,
                            "capsuleWidth": Double(layout.capsule.width),
                            "capsuleHeight": Double(layout.capsule.height),
                            "totalWidth": Double(layout.size.width),
                            "totalHeight": Double(layout.size.height),
                            "m6MonitorRect": [
                                "x": Double(layout.m6MonitorRect.minX),
                                "y": Double(layout.m6MonitorRect.minY),
                                "width": Double(layout.m6MonitorRect.width),
                                "height": Double(layout.m6MonitorRect.height),
                            ],
                        ])
                    }
                }
            }

            let widthJitter = (stateWidths.max() ?? 0) - (stateWidths.min() ?? 0)
            let heightJitter = (stateHeights.max() ?? 0) - (stateHeights.min() ?? 0)
            let widthDeltaFromOff = (stateWidths.max() ?? 0) - offLayout.capsule.width
            let heightDeltaFromOff = (stateHeights.max() ?? 0) - offLayout.capsule.height
            shapeReports[shape.name] = [
                "baselineOffCapsuleWidth": Double(offLayout.capsule.width),
                "baselineOffCapsuleHeight": Double(offLayout.capsule.height),
                "widthDeltaFromOff": Double(widthDeltaFromOff),
                "heightDeltaFromOff": Double(heightDeltaFromOff),
                "widthJitterAcross7States": Double(widthJitter),
                "heightJitterAcross7States": Double(heightJitter),
                "m6AutoOmitted": (stateEntries.first?["m6MonitorRect"] as? [String: Double])?["height"] == 0,
                "states": stateEntries,
            ]
        }

        // Scale variants (60%, 100%, 130%) in Dark & Light
        var scaleLines = paseoMetersOn
        scaleLines.m6Monitor = true
        let activeSnap = m6SampleStates[1].snapshot
        for scalePct in [60, 100, 130] {
            let factor = CGFloat(scalePct) / 100
            for (themeName, theme, backdropWhite) in [("dark", CapsuleTheme.dark, 0.16), ("light", CapsuleTheme.light, 0.86)] {
                let view = TurnCapsuleView()
                view.theme = theme
                view.icon = AppIcons.icon(scaleLines.app)
                view.meters = meterSample
                view.lines = scaleLines
                view.localCompute = activeSnap
                let natural = view.fittingSize
                let scaledSize = NSSize(width: ceil(natural.width * factor), height: ceil(natural.height * factor))
                view.frame = NSRect(origin: .zero, size: scaledSize)
                view.setBoundsSize(NSSize(width: scaledSize.width / factor, height: scaledSize.height / factor))
                let file = folder.appendingPathComponent("scale-\(scalePct)-\(themeName).png")
                renderView(view, scale: 2, backdropWhite: backdropWhite, to: file)
                pngCount += 1
            }
        }

        // Ctrl List with M6 footer (Dark & Light)
        var listCapsule = turnList.lines
        listCapsule.m6Monitor = true
        let m6List = ListContent.make(listCapsule, go: [], m6Lines: m6SampleStates[2].snapshot.listDetailLines)!
        for (themeName, theme, backdropWhite) in [("dark", CapsuleTheme.dark, 0.16), ("light", CapsuleTheme.light, 0.86)] {
            let capsule = TurnCapsuleView()
            capsule.theme = theme
            capsule.icon = AppIcons.icon(listCapsule.app)
            capsule.lines = listCapsule
            capsule.localCompute = m6SampleStates[2].snapshot
            let list = ListView()
            list.theme = theme
            list.content = m6List
            let cs = capsule.fittingSize, ls = list.fittingSize
            let width = max(cs.width, ls.width) + 40
            let height = cs.height + 6 + ls.height + 30
            let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            backdrop.wantsLayer = true
            backdrop.layer?.backgroundColor = NSColor(calibratedWhite: backdropWhite, alpha: 1).cgColor
            let capsuleRect = capsule.layout.capsule
            capsule.frame = NSRect(x: (width - capsuleRect.width) / 2 - capsuleRect.minX, y: ls.height + 6 + 15, width: cs.width, height: cs.height)
            list.frame = NSRect(x: (width - ls.width) / 2, y: 15, width: ls.width, height: ls.height)
            backdrop.addSubview(capsule)
            backdrop.addSubview(list)
            if let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                          pixelsWide: Int(ceil(backdrop.bounds.width * 2)),
                                          pixelsHigh: Int(ceil(backdrop.bounds.height * 2)),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = backdrop.bounds.size
                backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("list-m6-\(themeName).png"))
                pngCount += 1
            }
        }

        // B05: WCAG 2.1 AA (>= 4.5:1) contrast report — UNROUNDED, testing opaque AND alphaValue=0.97
        // in both sRGB and linear-light compositing over worst-case pure white & pure black backdrops.
        let panelAlpha = 0.97
        let pureWhite = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let pureBlack = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        func themeContrasts(_ t: CapsuleTheme) -> (report: [String: Any], m6MinUnrounded: Double, allMinUnrounded: Double) {
            let pairs: [(name: String, color: NSColor, isM6: Bool)] = [
                ("value_on_bg", t.value, true),
                ("label_on_bg", t.label, false),
                ("accent_on_bg", t.accent, true),
                ("m6Ok_on_bg", t.m6Ok, true),
                ("m6Warn_on_bg", t.m6Warn, true),
                ("m6Crit_on_bg", t.m6Crit, true),
                ("m6Muted_on_bg", t.m6Muted, true),
            ]
            var opaque: [String: Double] = [:]
            var alpha97SrgbWorst: [String: Double] = [:]
            var alpha97LinearWorst: [String: Double] = [:]
            var m6Min = Double.greatestFiniteMagnitude
            var allMin = Double.greatestFiniteMagnitude
            for pair in pairs {
                let op = CapsuleTheme.contrastRatio(pair.color, t.background)
                let srgbW = CapsuleTheme.compositedContrastRatio(pair.color, t.background, alpha: panelAlpha, backdrop: pureWhite, linearLight: false)
                let srgbB = CapsuleTheme.compositedContrastRatio(pair.color, t.background, alpha: panelAlpha, backdrop: pureBlack, linearLight: false)
                let linW = CapsuleTheme.compositedContrastRatio(pair.color, t.background, alpha: panelAlpha, backdrop: pureWhite, linearLight: true)
                let linB = CapsuleTheme.compositedContrastRatio(pair.color, t.background, alpha: panelAlpha, backdrop: pureBlack, linearLight: true)
                let worstSrgb = min(srgbW, srgbB)
                let worstLin = min(linW, linB)
                let pairMin = min(op, worstSrgb, worstLin)
                opaque[pair.name] = op
                alpha97SrgbWorst[pair.name] = worstSrgb
                alpha97LinearWorst[pair.name] = worstLin
                allMin = min(allMin, pairMin)
                if pair.isM6 { m6Min = min(m6Min, pairMin) }
            }
            return ([
                "opaque": opaque,
                "alpha097_srgb_worst": alpha97SrgbWorst,
                "alpha097_linear_worst": alpha97LinearWorst,
                "m6MinUnrounded": m6Min,
                "allMinUnrounded": allMin,
            ], m6Min, allMin)
        }
        let darkContrast = themeContrasts(.dark)
        let lightContrast = themeContrasts(.light)
        let m6MinUnrounded = min(darkContrast.m6MinUnrounded, lightContrast.m6MinUnrounded)
        let allMinUnrounded = min(darkContrast.allMinUnrounded, lightContrast.allMinUnrounded)

        let report: [String: Any] = [
            "pngCount": pngCount,
            "shapes": shapeReports,
            "wcagContrast": [
                "panelAlpha": panelAlpha,
                "dark": darkContrast.report,
                "light": lightContrast.report,
                "m6MinUnrounded": m6MinUnrounded,
                "allMinUnrounded": allMinUnrounded,
                "minRatio": m6MinUnrounded,
                "passesAA_4_5": m6MinUnrounded >= 4.5,
                "allThemeColorsPassAA_4_5": allMinUnrounded >= 4.5,
            ],
            "listM6Rows": m6List.rowCount,
            "listM6TopRow": m6List.m6TopRow,
        ]
        if let jsonData = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? jsonData.write(to: folder.appendingPathComponent("metrics.json"))
            print(String(decoding: jsonData, as: UTF8.self))
        }
    }
}
