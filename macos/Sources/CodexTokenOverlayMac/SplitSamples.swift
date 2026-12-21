import AppKit
import CodexTokenCore

/// Drafts of the week split (phase 8): made-up share files, Claude record and Codex logs in a temporary folder, run
/// through the real monitors, then the lists and the device manager drawn from what they say. Nothing of the user's is
/// read or written.
enum SplitSamples {
    static func render(to folder: URL, prefix: String) -> [String] {
        let now = Date()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("split-draft-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let devices = root.appendingPathComponent("drive/TokenOverlay/devices", isDirectory: true)
        try? FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        func ms(_ hoursAgo: Double) -> Int64 { now.addingTimeInterval(-hoursAgo * 3600).milliseconds }
        func minute(_ hoursAgo: Double) -> Int64 { ms(hoursAgo) / 60_000 }
        func write(_ value: Any, _ name: String, ageMinutes: Double) {
            let url = devices.appendingPathComponent(name)
            try? JSONSerialization.data(withJSONObject: value).write(to: url)
            try? FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-ageMinutes * 60)], ofItemAtPath: url.path)
        }
        let reset = now.addingTimeInterval(3 * 86400 + 3 * 3600)
        let codexReset = now.addingTimeInterval(2 * 86400 + 5 * 3600).milliseconds
        // Other devices: a Windows desktop (busy 70 h and 40 h ago, weight 200 at 40 h), a laptop (20 h ago), a friend's
        // PC (10 h ago), an old ID of the desktop (merged) and a tablet left out.
        write(["device": "pc-d35k0001", "name": "DESKTOP-1", "minutes": [[minute(70), minute(70) + 3], [minute(40), minute(40) + 2]],
               "weights": [[minute(40), 200]]], "pc-d35k0001.claude.json", ageMinutes: 3)
        write(["device": "pc-d35k0001", "name": "DESKTOP-1",
               "samples": [[ms(80), 3, codexReset], [ms(79.95), 12, codexReset]], "tokens": [[ms(79.95), 5000]]], "pc-d35k0001.codex.json", ageMinutes: 3)
        write(["device": "pc-1a9t0002", "name": "LAPTOP-1", "minutes": [[minute(20), minute(20) + 2]]], "pc-1a9t0002.claude.json", ageMinutes: 125)
        write(["device": "pc-1a9t0002", "name": "LAPTOP-1", "samples": [[ms(10), 21, codexReset], [ms(9.95), 26, codexReset]]],
              "pc-1a9t0002.codex.json", ageMinutes: 125)
        write(["device": "pc-f00d0003", "name": "FRIEND-PC", "minutes": [[minute(10), minute(10) + 1]]], "pc-f00d0003.claude.json", ageMinutes: 300)
        write(["device": "pc-01d00004", "name": "DESKTOP-1"], "pc-01d00004.codex.json", ageMinutes: 6 * 1440)
        write(["device": "pc-7ab00005", "name": "TABLET"], "pc-7ab00005.codex.json", ageMinutes: 2 * 1440)
        let me = "pc-3ac00000"
        let share = DriveShare(folder: devices, device: me, name: "Mac-mini")
        _ = share.readShared("codex", now: now)
        share.setOwner("pc-f00d0003", "친구1")
        share.merge("pc-01d00004", into: "pc-d35k0001")
        share.setExcluded("pc-7ab00005", true)

        // Claude: this Mac busy 90 h and 1 h ago, and 40 h ago with weight 100 next to the desktop's 200.
        let history = root.appendingPathComponent("plan-usage-history.json")
        let readings: [(Double, Int)] = [(96, 0), (89.5, 6), (69.5, 16), (39.5, 25), (19.5, 29), (9.5, 32), (5, 34), (0.5, 39)]
        let samples = readings.map { ["t": ms($0.0), "org": "o", "u": ["sd": $0.1]] as [String: Any] }
        try? JSONSerialization.data(withJSONObject: ["version": 2, "samples": samples]).write(to: history)
        let log = root.appendingPathComponent("projects/p/s.jsonl")
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let iso = ISO8601DateFormatter()
        let responses = [(90.0, "a"), (40.0, "b"), (1.0, "c")].map { hours, id in
            String(data: try! JSONSerialization.data(withJSONObject: ["type": "assistant", "timestamp": iso.string(from: now.addingTimeInterval(-hours * 3600)),
                                                                      "message": ["id": id, "usage": ["input_tokens": 100, "output_tokens": 0]]]), encoding: .utf8)!
        }
        try? (responses.joined(separator: "\n") + "\n").write(to: log, atomically: true, encoding: .utf8)
        let claude = WeeklyUsageMonitor(historyFiles: { [history] }, projects: root.appendingPathComponent("projects"), store: nil, apiFed: true,
                                        share: { share })
        claude.note(UsageApiResult(39, "정상", resetMs: reset.milliseconds), at: now.addingTimeInterval(-60))
        claude.update(now)

        // Codex: this Mac's requests 100 h and 50 h ago, a reading asked 30 h ago, the desktop's and the laptop's requests.
        let codexLog = root.appendingPathComponent("sessions/rollout-draft.jsonl")
        try? FileManager.default.createDirectory(at: codexLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        let codexLines = [(100.0, 0), (99.9, 3), (50, 12), (49.9, 18)].map { hours, percent in
            String(data: try! JSONSerialization.data(withJSONObject: ["timestamp": iso.string(from: now.addingTimeInterval(-hours * 3600)),
                "payload": ["type": "token_count", "info": ["last_token_usage": ["input_tokens": 4000, "cached_input_tokens": 0, "output_tokens": 100]],
                            "rate_limits": ["limit_id": "codex", "primary": ["used_percent": Double(percent), "window_minutes": 10080,
                                                                            "resets_at": codexReset / 1000]]]]), encoding: .utf8)!
        }
        try? (codexLines.joined(separator: "\n") + "\n").write(to: codexLog, atomically: true, encoding: .utf8)
        let codex = CodexWeeklyMonitor(roots: [root.appendingPathComponent("sessions")], share: { share })
        codex.note(UsageApiResult(21, "정상", resetMs: codexReset), at: now.addingTimeInterval(-30 * 3600))
        codex.note(UsageApiResult(26, "정상", resetMs: codexReset, resetCredits: 2), at: now.addingTimeInterval(-60))
        codex.update(now)

        let base = CapsuleSamples.weekLists(prefix: prefix, now: now)
        var lists: [(name: String, lines: CapsuleLines, list: ListContent)] = []
        if let footer = claude.footer, let list = ListContent.make(base[0].lines, go: [], week: footer) { lists.append(("\(prefix)claude", base[0].lines, list)) }
        if let footer = codex.footer, let list = ListContent.make(base[1].lines, go: [], week: footer) { lists.append(("\(prefix)codex", base[1].lines, list)) }
        CapsuleSamples.renderList(lists, to: folder)
        var names = lists.map(\.name)
        print("claude:", claude.footer ?? "-")
        print("codex:", codex.footer ?? "-")

        // The device manager over the same folder, its path shown as on this Mac.
        let link = DriveShareLink(detect: { share }, enabled: true)
        _ = share.readShared("claude", now: now)
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let manager = DeviceManagerWindow(link: link) { _ in }
            manager.folderText = { _ in "~/Library/CloudStorage/GoogleDrive-…/내 드라이브/TokenOverlay" }
            manager.now = { now }
            manager.fill()
            guard let window = manager.window, let frame = window.contentView?.superview else { continue }
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            frame.layoutSubtreeIfNeeded()
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
                frame.cacheDisplay(in: frame.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(prefix)devices-\(name).png"))
            }
            names.append("\(prefix)devices")
        }
        return names
    }
}
