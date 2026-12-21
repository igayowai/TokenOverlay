import Foundation
import Testing
@testable import CodexTokenCore

// Ported from the Windows self-checks (pc/tokenoverlay-main): AutoCapsuleChecks.cs — the meters' row (bars 7:8, a
// margin apart, the last dropped first, a long model name broken, the capsule widened for a short turn line), the CPU
// lines (CpuTop: groups, launchers, sessions, orphans, Codex threads, two lines, mod reports, environment ids), the CPU
// and memory readings (CpuUsage.Between, CpuPercent) and the third bar (GpuReading); ClaudeChecks.cs — the meters
// start off. Windows program names become the Mac's (no ".exe", apps in bundles, launchd as the root).

private let sid = "1a2b3c4d-0000-4000-8000-000000000001"
private func title(_ id: String) -> String? { id == sid ? "토큰 오버레이" : nil }
private func P(_ pid: Int32, _ parent: Int32, _ path: String, _ used: Int64, _ session: String? = nil,
               paseoAgent: String? = nil, created: Int64 = 10) -> CpuTop.Proc {
    CpuTop.Proc(pid: pid, parent: parent, path: path, created: created, used: used, session: session, paseoAgent: paseoAgent)
}

private let launchd = P(1, 0, "/sbin/launchd", 0)
private let claudeApp = "/Applications/Claude.app/Contents/MacOS/Claude"
private let claudeCode = "/Users/u/Library/Application Support/Claude/claude-code/2.1/x/claude.app/Contents/MacOS/claude"
private let chatGPT = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
private let codexCLI = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"

/// Chrome (two processes), the Claude app with a session (`--resume`) running python and a fresh session running node.
private func tree(python: Int64, chrome: Int64, node: Int64) -> [CpuTop.Proc] {
    [launchd,
     P(200, 1, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", chrome / 4),
     P(201, 200, "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", chrome - chrome / 4),
     P(300, 1, claudeApp, 5), P(310, 300, claudeCode, 0, sid), P(320, 310, "/bin/zsh", 0), P(330, 320, "/usr/local/bin/python", python),
     P(340, 300, claudeCode, 1, ""), P(350, 340, "/opt/homebrew/bin/node", node)]
}

/// python workers under `timeout` whose shell exited: macOS hands them to launchd (seen on Windows 2026-11-09).
private let orphaned = [launchd, P(700, 1, "/opt/homebrew/bin/gtimeout", 0), P(701, 700, "/opt/homebrew/bin/gtimeout", 0),
                        P(702, 701, "/usr/local/bin/python", 2), P(703, 702, "/usr/local/bin/python", 30), P(704, 702, "/usr/local/bin/python", 31)]

private func block(_ vars: String...) -> [UInt8] { Array((vars.joined(separator: "\0") + "\0\0").utf8) }

@Suite struct CpuLines {
    @Test func heaviestGroupAndSessions() {
        let reused = [launchd, P(500, 1, "/usr/local/bin/game", 5, created: 50), P(600, 500, "/usr/local/bin/helper", 70, created: 20)]
        #expect(CpuTop.line(tree(python: 50, chrome: 40, node: 20), capacity: 1000, titleOf: title) == "5% Claude 토큰 오버레이")
        #expect(CpuTop.line(tree(python: 20, chrome: 40, node: 10), capacity: 1000, titleOf: title) == "4% Google Chrome")
        #expect(CpuTop.line(tree(python: 20, chrome: 40, node: 60), capacity: 1000, titleOf: title) == "6% Claude " + CpuTop.unknownSession)
        #expect(CpuTop.line(tree(python: 50, chrome: 40, node: 20), capacity: 1000, titleOf: { _ in nil }) == "5% Claude 1a2b3c4d")
        #expect(CpuTop.line(reused, capacity: 1000, titleOf: title) == "7% helper")
        #expect(CpuTop.line(orphaned, capacity: 1000, titleOf: title) == "6% python")
        #expect(CpuTop.line(tree(python: 0, chrome: 0, node: 0).map { var p = $0; p.used = -1; return p }, capacity: 1000, titleOf: title) == nil)
        #expect(CpuTop.line(tree(python: 50, chrome: 40, node: 20), capacity: 0, titleOf: title) == nil)
        #expect(CpuTop.sessionOf("\(claudeCode) --output-format stream-json --resume \(sid) --verbose") == sid)
        #expect(CpuTop.sessionOf("claude --output-format stream-json --await-claim") == "")
        #expect(CpuTop.sessionOf("\(claudeApp) --type=renderer --user-data-dir=x") == nil)
    }

    /// 2026-11-15, the user: who started the busiest work, by its icon, for GPT, OpenCode, DeepSeek, Antigravity too;
    /// the nearest app wins; an app's own processes show it alone ("· 앱").
    @Test func launcherGoesFirst() {
        func under(_ chain: CpuTop.Proc...) -> [CpuTop.Proc] { [launchd] + chain }
        let gpt = under(P(800, 1, chatGPT, 2), P(810, 800, codexCLI, 1), P(820, 810, "/bin/zsh", 0), P(830, 820, "/usr/local/bin/python", 90))
        let gptHelper = under(P(800, 1, chatGPT, 2), P(810, 800, "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex-code-mode-host", 70))
        let openCode = under(P(800, 1, "/Applications/OpenCode.app/Contents/MacOS/OpenCode", 2),
                             P(810, 800, "/Users/u/Library/Application Support/ai.opencode.desktop/cli/2.4.4-arm64/opencode-cli", 3),
                             P(820, 810, "/opt/homebrew/bin/node", 121))
        let deepSeek = under(P(800, 1, "/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness", 2),
                             P(810, 800, "/usr/local/bin/python", 200))
        let antigravity = under(P(800, 1, "/Applications/Antigravity.app/Contents/MacOS/Antigravity", 30),
                                P(810, 800, "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app/Contents/MacOS/Antigravity Helper", 50),
                                P(820, 800, "/Applications/Antigravity.app/Contents/Resources/bin/language_server", 1))
        let app = under(P(800, 1, claudeApp, 40))
        let handed = tree(python: 5, chrome: 4, node: 2) + [P(360, 310, codexCLI, 1), P(370, 360, "/usr/local/bin/python", 80)]
        let lines = [gpt, gptHelper, openCode, deepSeek, antigravity, app, handed].map { CpuTop.line($0, capacity: 1000, titleOf: title) }
        #expect(lines == ["9% GPT python", "7% GPT · 앱", "13% OpenCode node", "20% DeepSeek python", "8% Antigravity · 앱", "4% Claude · 앱",
                          "9% GPT 토큰 오버레이"])
        #expect(CpuTop.launcherOf(exe: "CODEX")?.word == "GPT")
        #expect(CpuTop.launcherOf(exe: "opencode-pty")?.word == "OpenCode")
        #expect(CpuTop.launcherOf(exe: "python") == nil)
        #expect(CpuTop.launcherWord("Claude") != nil && CpuTop.launcherWord("python") == nil)
        #expect(CpuTop.isShareWord("0%") && CpuTop.isShareWord("15%") && CpuTop.isShareWord("100%"))
        #expect(!CpuTop.isShareWord("") && !CpuTop.isShareWord("%") && !CpuTop.isShareWord("CPU") && !CpuTop.isShareWord("15%x"))
    }

    @Test func nativeClaudeVersionBinaryIsNormalized() {
        let native = "/Users/u/.local/share/claude/versions/2.1.335"
        let custom = "/opt/claude/versions/2.2.0-beta.1"
        let nestedHelper = "/Users/u/.local/share/claude/versions/2.1.335/helpers/python"
        #expect(CpuTop.isClaudeVersionBinary(native))
        #expect(CpuTop.isClaudeVersionBinary(custom))
        #expect(!CpuTop.isClaudeVersionBinary(nestedHelper))
        #expect(!CpuTop.isClaudeVersionBinary("/Users/u/.local/share/claude/versions/"))
        #expect(CpuTop.executableName(for: native) == "claude")
        #expect(CpuTop.executableName(for: nestedHelper) == "python")
        #expect(CpuTop.launcherOf(exe: native)?.word == "Claude")

        // Child python under a native versioned Claude binary matches Claude launcher and session title.
        let withChild = [launchd, P(310, 1, native, 2, sid), P(320, 310, "/bin/zsh", 0), P(330, 320, "/usr/local/bin/python", 50)]
        #expect(CpuTop.line(withChild, capacity: 1000, titleOf: title) == "5% Claude 토큰 오버레이")

        // Native versioned Claude binary itself shows "Claude", never "2.1.335".
        let selfBusy = [launchd, P(310, 1, native, 50, sid)]
        #expect(CpuTop.line(selfBusy, capacity: 1000, titleOf: title) == "5% Claude 토큰 오버레이")
        let selfNoSession = [launchd, P(310, 1, native, 50)]
        #expect(CpuTop.line(selfNoSession, capacity: 1000, titleOf: title) == "5% Claude · 앱")

        // Under Paseo without PASEO_AGENT_ID, native Claude still splits as a Claude agent.
        let paseoPlugin = "/Applications/Paseo.app/Contents/Frameworks/Paseo Helper (Plugin).app/Contents/MacOS/Paseo Helper (Plugin)"
        let paseoNative = [launchd, P(100, 1, paseoPlugin, 10), P(200, 100, native, 5), P(201, 200, "/usr/local/bin/python", 200)]
        let row = CpuTop.lines(paseoNative, capacity: 1000, titleOf: title, count: 1)[0]
        #expect(row.text == "20% Paseo Claude python" && row.host == CpuTop.paseoLauncher && row.launcher?.word == "Claude" && !row.named)
    }

    @Test func utf8FastPathMatchesUnicodeAndCaseEdgeCases() {
        // Case-insensitive /Claude/Versions/<ver> including Korean parent directories.
        let koreanClaude = "/Users/한글사용자/.local/share/Claude/Versions/1.2.3"
        #expect(CpuTop.isClaudeVersionBinary(koreanClaude))
        #expect(CpuTop.executableName(for: koreanClaude) == "claude")
        #expect(CpuTop.launcherOf(exe: koreanClaude)?.word == "Claude")
        #expect(!CpuTop.isClaudeVersionBinary("/Users/한글사용자/.local/share/Claude/Versions/1.2.3/helper"))
        #expect(!CpuTop.isClaudeVersionBinary("/Users/한글사용자/.local/share/Claude/Versions/"))

        // Outermost .app/.APP and Korean/Unicode bundle names.
        let nestedCase = "/Applications/ChatGPT.APP/Contents/Resources/CodexCLI.app/Contents/MacOS/codex"
        #expect(CpuTop.appPath(nestedCase) == "/Applications/ChatGPT.app")
        let nestedProc = P(10, 1, nestedCase, 0)
        #expect(nestedProc.app == "ChatGPT")
        #expect(CpuTop.launcherOf(nestedProc)?.word == "GPT")

        let trailingApp = "/Applications/Paseo.APP"
        #expect(CpuTop.appPath(trailingApp) == "/Applications/Paseo.app")
        let trailingProc = P(11, 1, trailingApp, 0)
        #expect(trailingProc.app == "Paseo")
        #expect(CpuTop.launcherOf(trailingProc) == CpuTop.paseoLauncher)

        let koreanApp = "/Users/한글/Applications/한글 앱.APP/Contents/MacOS/한글 바이너리"
        #expect(CpuTop.appPath(koreanApp) == "/Users/한글/Applications/한글 앱.app")
        let koreanProc = P(12, 1, koreanApp, 0)
        #expect(koreanProc.app == "한글 앱")
        #expect(koreanProc.exe == "한글 바이너리")
        #expect(CpuTop.launcherOf(koreanProc) == nil)

        // Non-bundle paths containing ".app" substring, bare names, trailing slashes, and roots.
        #expect(CpuTop.appPath("/usr/local/bin/myapp.applet") == nil)
        #expect(CpuTop.appPath("/usr/local/bin/python") == nil)
        #expect(CpuTop.appPath("abc") == nil)
        #expect(CpuTop.executableName(for: "") == "")
        #expect(CpuTop.executableName(for: "/") == "/")
        #expect(CpuTop.executableName(for: "/usr/local/bin/") == "bin")
        #expect(CpuTop.executableName(for: "python") == "python")
        #expect(CpuTop.isRoot(P(50, 1, "/System/Library/CoreServices/WindowServer", 0)))
        #expect(!CpuTop.isRoot(P(51, 1, "/usr/local/bin/python", 0)))
    }

    /// 2026-11-18: an OpenCode CLI a Claude session had started ran python; Claude's icon goes ahead of the name then,
    /// never for Claude's own work or a name that is no Claude session's.
    @Test func claudeBadgeForAnotherAppsWork() {
        let handedOpenCode = [launchd, P(900, 1, "/opt/homebrew/bin/opencode", 2, sid), P(910, 900, "/bin/bash", 0), P(920, 910, "/usr/local/bin/python", 480)]
        let handed = tree(python: 5, chrome: 4, node: 2) + [P(360, 310, codexCLI, 1), P(370, 360, "/usr/local/bin/python", 80)]
        func badge(_ procs: [CpuTop.Proc]) -> Bool { CpuTop.lines(procs, capacity: 1000, titleOf: title, count: 1)[0].claudeName }
        let gpt = [launchd, P(800, 1, chatGPT, 2), P(830, 800, "/usr/local/bin/python", 90)]
        #expect(CpuTop.line(handedOpenCode, capacity: 1000, titleOf: title) == "48% OpenCode 토큰 오버레이")
        #expect(badge(handedOpenCode) && badge(handed))
        #expect(!badge(tree(python: 50, chrome: 40, node: 20)) && !badge(gpt) && !badge([launchd, P(800, 1, claudeApp, 40)]))
        #expect(!badge(orphaned.map { var p = $0; if p.pid == 700 { p.session = sid }; return p }))
    }

    @Test func freshSessionNamedByItsModsReport() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cputop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(#"{"v":1,"code":9,"sessionId":"\#(sid)","pid":340}"#.utf8).write(to: folder.appendingPathComponent(sid + ".json"))
        let stale = folder.appendingPathComponent("aaaaaaaa-0000-0000-0000-000000000000.json")
        try Data(#"{"v":1,"code":9,"sessionId":"aaaaaaaa-0000-0000-0000-000000000000","pid":350}"#.utf8).write(to: stale)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-300)], ofItemAtPath: stale.path)
        try Data(#"{"v":1,"code":8,"sessionId":"bbbbbbbb-0000-0000-0000-000000000000"}"#.utf8)
            .write(to: folder.appendingPathComponent("bbbbbbbb-0000-0000-0000-000000000000.json"))
        #expect(CpuTop.readSessionPids(folder: folder) == [340: sid])
    }

    /// 2026-11-10: work whose shell has exited is named by the session id in its environment, that variable alone.
    @Test func orphanedWorkNamedFromItsEnvironment() {
        let heads = CpuTop.orphans(orphaned)
        #expect(heads == [700: 704])
        #expect(CpuTop.orphans(tree(python: 50, chrome: 40, node: 20)).isEmpty)
        let named = orphaned.map { var p = $0; if p.pid == 700 { p.session = sid }; return p }
        #expect(CpuTop.line(named, capacity: 1000, titleOf: title) == "6% Claude 토큰 오버레이")
        #expect(CpuTop.findSession(block("PATH=/usr/bin", "CLAUDE_CODE_SESSION_ID=" + sid, "OTHER=1")) == sid)
        #expect(CpuTop.findSession(block("CLAUDE_CODE_SESSION_ID=" + sid)) == sid)
        #expect(CpuTop.findSession(block("XCLAUDE_CODE_SESSION_ID=" + sid)) == nil)
        #expect(CpuTop.findSession(block("CLAUDE_CODE_SESSION_ID=not-an-id-at-all-but-36-chars-long!!")) == nil)
        #expect(CpuTop.findSession(block("PATH=/usr/bin")) == nil)
        // Mac: an app or a system program under launchd is never taken for orphaned work.
        #expect(CpuTop.orphans([launchd, P(300, 1, claudeApp, 9), P(400, 1, "/usr/libexec/trustd", 9)]).isEmpty)
    }

    /// 2026-11-15: Codex's work is named by its thread (CODEX_THREAD_ID), only for work GPT started outside a Claude
    /// session; the busiest two groups, each with its own launcher.
    @Test func codexThreadAndTwoLines() {
        let thread = "00000000-0000-7000-8000-00000000c0de"
        func threadOf(_ p: CpuTop.Proc) -> String? { p.exe == "python" ? "코덱스 스레드" : nil }
        let codex = [launchd, P(800, 1, chatGPT, 2), P(810, 800, codexCLI, 1), P(820, 810, "/bin/zsh", 0), P(830, 820, "/usr/local/bin/python", 90)]
        let seek = [launchd, P(800, 1, "/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness", 2), P(810, 800, "/usr/local/bin/python", 200)]
        let handedOver = tree(python: 5, chrome: 4, node: 2) + [P(360, 310, codexCLI, 1), P(370, 360, "/usr/local/bin/python", 80)]
        let lines = [CpuTop.line(codex, capacity: 1000, titleOf: title, codexThreadOf: threadOf),
                     CpuTop.line(codex, capacity: 1000, titleOf: title, codexThreadOf: { _ in nil }),
                     CpuTop.line(seek, capacity: 1000, titleOf: title, codexThreadOf: threadOf),
                     CpuTop.line(handedOver, capacity: 1000, titleOf: title, codexThreadOf: threadOf)]
        #expect(lines == ["9% GPT 코덱스 스레드", "9% GPT python", "20% DeepSeek python", "9% GPT 토큰 오버레이"])
        #expect(CpuTop.findCodexThread(block("PATH=/usr/bin", "CODEX_THREAD_ID=" + thread, "OTHER=1")) == thread)
        #expect(CpuTop.findCodexThread(block("CLAUDE_CODE_SESSION_ID=" + sid)) == nil)
        #expect(CpuTop.findSession(block("CODEX_THREAD_ID=" + thread)) == nil)
        let two = CpuTop.lines(codex + [P(900, 1, "/Applications/KakaoTalk.app/Contents/MacOS/KakaoTalk", 40)], capacity: 1000, titleOf: title,
                               codexThreadOf: threadOf)
        let alone = CpuTop.lines([launchd, P(900, 1, "/Applications/KakaoTalk.app/Contents/MacOS/KakaoTalk", 40)], capacity: 1000, titleOf: title,
                                 codexThreadOf: threadOf)
        #expect(two.map(\.text) == ["9% GPT 코덱스 스레드", "4% KakaoTalk"] && two[0].heaviest == 830 && two[0].named && two[1].launcher == nil && !two[1].named)
        #expect(alone.map(\.text) == ["4% KakaoTalk"] && CpuTop.lines(codex, capacity: 0, titleOf: title).isEmpty)
    }

    /// Mac: an app's pieces (its helpers, and those launchd started from its bundle) are one group named by the app.
    @Test func appBundleIsOneGroup() {
        let chrome = [launchd, P(200, 1, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", 20),
                      P(210, 1, "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/chrome_crashpad_handler", 40),
                      P(900, 1, "/Applications/KakaoTalk.app/Contents/MacOS/KakaoTalk", 40)]
        #expect(CpuTop.lines(chrome, capacity: 1000, titleOf: title).map(\.text) == ["6% Google Chrome", "4% KakaoTalk"])
        #expect(CpuTop.appPath("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex") == "/Applications/ChatGPT.app")
        #expect(CpuTop.appPath("/usr/local/bin/python") == nil)
    }

    @Test func runtimeLogos() {
        let tools: [(CpuTop.ProgramIcon.Mark, [String])] = [
            (.python, ["python", "pythonw", "python3", "Python3.14", "pythonw3.15"]),
            (.node, ["node"]), (.bun, ["bun"]), (.deno, ["deno"]),
            (.rust, ["cargo", "rustc", "rust-analyzer", "clippy-driver"]),
            (.swift, ["swift", "swiftc", "swift-frontend", "sourcekit-lsp"]),
            (.go, ["go", "gopls"]), (.java, ["java", "javaw", "javac"]), (.kotlin, ["kotlin", "kotlinc"]),
            (.ruby, ["ruby", "rubyw"]), (.php, ["php", "php-cgi"]), (.dotnet, ["dotnet"]),
            (.lua, ["lua"]), (.perl, ["perl"]), (.julia, ["julia"]), (.r, ["Rscript"]),
            (.clang, ["clang", "clang++", "cc", "c++", "gcc", "g++", "ld", "lld"]),
            (.git, ["git"]), (.docker, ["docker"]), (.ffmpeg, ["ffmpeg", "ffprobe"]), (.ripgrep, ["rg"]),
        ]
        for (mark, names) in tools {
            for name in names {
                #expect(CpuTop.hasLogo(name))
                let row = CpuTop.lines([P(12, 1, "/bin/" + name, 12)], capacity: 100, titleOf: title).first?.topRow
                #expect(row == CpuTop.TopRow("12% " + name, programIcon: .builtIn(mark)))
            }
        }
        for name in ["py", "pythonista", "python3.x", "nodemon", "cargo-watch", "KakaoTalk", "Spotlight", "dvsd"] {
            #expect(!CpuTop.hasLogo(name))
        }
        #expect(CpuTop.isPython("python") && !CpuTop.isPython("java"))
    }

    @Test func programIconsKeepSessionTitlesAndAvoidLauncherDuplicates() {
        let chrome = "/Applications/Google Chrome.app"
        let helper = chrome + "/Contents/Helpers/Chrome Helper.app/Contents/MacOS/Chrome Helper"
        func row(_ path: String) -> CpuTop.TopRow {
            CpuTop.formatRanked(percent: 48, heaviest: P(88, 1, path, 48), session: nil, paseoAgent: "agent",
                                rawLauncher: nil, titleOf: title,
                                paseoAgentOf: { _ in .init(title: "SECS 2R", provider: "antigravity") }).topRow
        }
        let python = row("/bin/python3.15")
        #expect(python == CpuTop.TopRow("48% Paseo Antigravity SECS 2R", host: HostApp.paseo.bundleID,
                                       launcher: HostApp.antigravity.bundleID, programIcon: .builtIn(.python), named: true))
        #expect(row(helper).programIcon == .app(chrome) && row(helper).text == python.text)
        #expect(row("recorded").programIcon == nil && row("recorded").text == python.text + " · recorded")
        #expect(row("agy").programIcon == nil && row("agy").text == python.text)
        let app = CpuTop.lines([P(55, 1, claudeApp, 12)], capacity: 100, titleOf: title).first?.topRow
        #expect(app == CpuTop.TopRow("12% Claude · 앱", launcher: HostApp.claude.bundleID))
    }

    /// A live process's environment gives its session id (the variable alone). macOS hides the environment of Apple's
    /// own (platform) programs such as /bin/sleep from other processes; python, node and the like are readable, so the
    /// check runs an ad-hoc signed copy of sleep.
    @Test func liveEnvironment() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cputop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sleeper = folder.appendingPathComponent("sleep")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: sleeper)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "-s", "-", sleeper.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        func child(_ session: String?, paseoAgent: String? = nil) throws -> Process {
            let p = Process()
            p.executableURL = sleeper
            p.arguments = ["5"]
            var environment = ProcessInfo.processInfo.environment
            environment.removeValue(forKey: "CLAUDE_CODE_SESSION_ID")
            environment.removeValue(forKey: "PASEO_AGENT_ID")
            if let session { environment["CLAUDE_CODE_SESSION_ID"] = session }
            if let paseoAgent { environment["PASEO_AGENT_ID"] = paseoAgent }
            p.environment = environment
            try p.run()
            return p
        }
        let paseoID = "2b3c4d5e-0000-4000-8000-000000000002"
        let marked = try child(sid, paseoAgent: paseoID), plain = try child(nil)
        defer { marked.terminate(); plain.terminate() }
        Thread.sleep(forTimeInterval: 0.1)
        #expect(CpuTopSampler.sessionFromEnvironment(marked.processIdentifier) == sid)
        #expect(CpuTopSampler.sessionFromEnvironment(plain.processIdentifier) == nil)
        #expect(CpuTopSampler.paseoAgentFromEnvironment(marked.processIdentifier) == paseoID)
        #expect(CpuTopSampler.paseoAgentFromEnvironment(plain.processIdentifier) == nil)
    }

    /// Paseo splits its own UI/daemon from each agent it launched and prefixes `[Paseo]` ahead of the agent's launcher.
    @Test func paseoSplitsAgentsAndShowsHost() throws {
        let paseoApp = "/Applications/Paseo.app/Contents/MacOS/Paseo"
        let paseoRenderer = "/Applications/Paseo.app/Contents/Frameworks/Paseo Helper (Renderer).app/Contents/MacOS/Paseo Helper (Renderer)"
        let paseoPlugin = "/Applications/Paseo.app/Contents/Frameworks/Paseo Helper (Plugin).app/Contents/MacOS/Paseo Helper (Plugin)"
        let agy = "/Users/u/.local/bin/agy"
        let pyApp = "/opt/homebrew/Cellar/python@3.14/3.14.10/Frameworks/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python"
        let idA = "aaaaaaaa-1111-4000-8000-00000000000a"
        let idB = "bbbbbbbb-2222-4000-8000-00000000000b"
        let idC = "cccccccc-3333-4000-8000-00000000000c"
        let idD = "dddddddd-4444-4000-8000-00000000000d"
        let infos: [String: CpuTop.PaseoAgentInfo] = [
            idA: .init(title: "Track 3·4·5 LOSO", provider: "antigravity"),
            idB: .init(title: "Track 1·2 소형", provider: "antigravity"),
            idC: .init(title: "리뷰 에이전트", provider: "codex"),
            idD: .init(title: "버그 수정", provider: "claude"),
        ]
        let paseoTree: [CpuTop.Proc] = [
            launchd,
            P(100, 1, paseoApp, 20),
            P(101, 100, paseoRenderer, 70),
            P(102, 100, paseoPlugin, 10), // Supervisor/Daemon
            P(200, 102, agy, 5, paseoAgent: idA),
            P(201, 200, pyApp, 130),
            P(202, 201, pyApp, 145),
            P(300, 102, agy, 4, paseoAgent: idB),
            P(301, 300, "/bin/zsh", 0),
            P(302, 301, pyApp, 266),
        ]
        let rows = CpuTop.lines(paseoTree, capacity: 1000, titleOf: title, count: 3, paseoAgentOf: { infos[$0] })
        #expect(rows.map(\.text) == [
            "28% Paseo Antigravity Track 3·4·5 LOSO",
            "27% Paseo Antigravity Track 1·2 소형",
            "10% Paseo · 앱",
        ])
        #expect(rows[0].host == CpuTop.paseoLauncher && rows[0].launcher?.word == "Antigravity" && !rows[0].claudeName && rows[0].named)
        #expect(rows[1].host == CpuTop.paseoLauncher && rows[1].launcher?.word == "Antigravity" && !rows[1].claudeName && rows[1].named)
        #expect(rows[2].host == nil && rows[2].launcher == CpuTop.paseoLauncher && !rows[2].named)

        // Long child binary name goes after the Paseo sub-agent title so it never pushes the title off-screen.
        let idE = "eeeeeeee-5555-4000-8000-00000000000e"
        let longBinTree = [
            launchd, P(100, 1, paseoApp, 2), P(102, 100, paseoPlugin, 1),
            P(200, 102, agy, 2, paseoAgent: idE),
            P(201, 200, "/Users/u/work/target/release/recorded-59027bffd9829193", 148),
        ]
        let longBinRow = CpuTop.lines(longBinTree, capacity: 1000, titleOf: title, count: 1, paseoAgentOf: {
            $0 == idE ? .init(title: "SECS 2R P0+P1 Rust 엔진", provider: "antigravity") : nil
        })[0]
        #expect(longBinRow.text == "15% Paseo Antigravity SECS 2R P0+P1 Rust 엔진 · recorded-59027bffd9829193"
                && longBinRow.host == CpuTop.paseoLauncher && longBinRow.launcher?.word == "Antigravity" && longBinRow.named)

        // When `agy` itself is busiest inside Paseo: shows the agent's title (not "· 앱"), or short id when unnamed.
        let busyAgy = [launchd, P(100, 1, paseoApp, 2), P(102, 100, paseoPlugin, 1), P(200, 102, agy, 120, paseoAgent: idA)]
        let busyAgyNamed = CpuTop.lines(busyAgy, capacity: 1000, titleOf: title, count: 1, paseoAgentOf: { infos[$0] })[0]
        let busyAgyFallback = CpuTop.lines(busyAgy, capacity: 1000, titleOf: title, count: 1, paseoAgentOf: { _ in nil })[0]
        #expect(busyAgyNamed.text == "12% Paseo Antigravity Track 3·4·5 LOSO" && busyAgyNamed.named)
        #expect(busyAgyFallback.text == "12% Paseo Antigravity aaaaaaaa" && busyAgyFallback.named)

        // Fallback without PASEO_AGENT_ID: child agents under Paseo still split from Paseo and each other.
        let noEnv = [
            launchd, P(100, 1, paseoApp, 50), P(102, 100, paseoPlugin, 10),
            P(200, 102, agy, 5), P(201, 200, pyApp, 275),
            P(300, 102, agy, 5), P(301, 300, pyApp, 195),
        ]
        let noEnvRows = CpuTop.lines(noEnv, capacity: 1000, titleOf: title, count: 3)
        #expect(noEnvRows.map(\.text) == ["28% Paseo Antigravity Python", "20% Paseo Antigravity Python", "6% Paseo · 앱"])
        #expect(noEnvRows[0].host == CpuTop.paseoLauncher && noEnvRows[0].launcher?.word == "Antigravity" && !noEnvRows[0].named)
        #expect(!noEnvRows[1].named && !noEnvRows[2].named)

        // Paseo Codex and Claude agents.
        let paseoCodex = [launchd, P(100, 1, paseoPlugin, 1), P(400, 100, codexCLI, 2, paseoAgent: idC), P(401, 400, "/usr/local/bin/python", 250)]
        #expect(CpuTop.line(paseoCodex, capacity: 1000, titleOf: title, codexThreadOf: { _ in "코덱스 스레드" },
                            paseoAgentOf: { infos[$0] }) == "25% Paseo GPT 리뷰 에이전트")
        #expect(CpuTop.line(paseoCodex, capacity: 1000, titleOf: title, codexThreadOf: { _ in "코덱스 스레드" },
                            paseoAgentOf: { _ in .init(title: "", provider: "codex") }) == "25% Paseo GPT 코덱스 스레드")
        let paseoClaude = [launchd, P(100, 1, paseoPlugin, 1), P(500, 100, claudeCode, 2, sid, paseoAgent: idD), P(501, 500, "/usr/local/bin/python", 220)]
        let claudeRow = CpuTop.lines(paseoClaude, capacity: 1000, titleOf: title, count: 1, paseoAgentOf: { infos[$0] })[0]
        #expect(claudeRow.text == "22% Paseo Claude 버그 수정" && claudeRow.host == CpuTop.paseoLauncher
                && claudeRow.launcher?.word == "Claude" && !claudeRow.claudeName && claudeRow.named)
        // Paseo non-Claude agent with empty title falling back to a Claude session title sets claudeName badge.
        let paseoHandedOpenCode = [launchd, P(100, 1, paseoPlugin, 1), P(510, 100, "/opt/homebrew/bin/opencode", 2, sid, paseoAgent: idD), P(511, 510, "/usr/local/bin/python", 220)]
        let handedFallbackRow = CpuTop.lines(paseoHandedOpenCode, capacity: 1000, titleOf: title, count: 1,
                                             paseoAgentOf: { _ in .init(title: "", provider: "opencode") })[0]
        #expect(handedFallbackRow.text == "22% Paseo OpenCode 토큰 오버레이"
                && handedFallbackRow.host == CpuTop.paseoLauncher && handedFallbackRow.launcher?.word == "OpenCode"
                && handedFallbackRow.named && handedFallbackRow.claudeName)
        let handedTitledRow = CpuTop.lines(paseoHandedOpenCode, capacity: 1000, titleOf: title, count: 1,
                                           paseoAgentOf: { _ in .init(title: "오픈코드 에이전트", provider: "opencode") })[0]
        #expect(handedTitledRow.text == "22% Paseo OpenCode 오픈코드 에이전트" && !handedTitledRow.claudeName)

        // Orphaned worker that kept PASEO_AGENT_ID: recovers provider + title when known, else falls back to Paseo + short id.
        let orphanPaseo = [launchd, P(700, 1, "/usr/local/bin/python", 200, paseoAgent: idA)]
        #expect(CpuTop.orphans(orphanPaseo).isEmpty)
        let orphanKnown = CpuTop.lines(orphanPaseo, capacity: 1000, titleOf: title, count: 1, paseoAgentOf: { infos[$0] })[0]
        #expect(orphanKnown.text == "20% Paseo Antigravity Track 3·4·5 LOSO" && orphanKnown.host == CpuTop.paseoLauncher
                && orphanKnown.launcher?.word == "Antigravity" && orphanKnown.named)
        let orphanUnknown = CpuTop.lines(orphanPaseo, capacity: 1000, titleOf: title, count: 1, paseoAgentOf: { _ in nil })[0]
        #expect(orphanUnknown.text == "20% Paseo aaaaaaaa" && orphanUnknown.host == nil
                && orphanUnknown.launcher == CpuTop.paseoLauncher && orphanUnknown.named)

        // User shell in Paseo's terminal (no PASEO_AGENT_ID, no agent launcher): stays Paseo python.
        let paseoTerm = [launchd, P(105, 1, paseoPlugin, 1), P(106, 105, "/bin/zsh", 0), P(107, 106, "/usr/local/bin/python", 150)]
        let termRow = CpuTop.lines(paseoTerm, capacity: 1000, titleOf: title, count: 1)[0]
        #expect(termRow.text == "15% Paseo python" && termRow.host == nil && termRow.launcher == CpuTop.paseoLauncher && !termRow.named)

        // Standalone Antigravity.app outside Paseo has no Paseo host.
        let standaloneAgy = [launchd, P(800, 1, "/Applications/Antigravity.app/Contents/MacOS/Antigravity", 10), P(801, 800, "/usr/local/bin/python", 300)]
        let agyRow = CpuTop.lines(standaloneAgy, capacity: 1000, titleOf: title, count: 1)[0]
        #expect(agyRow.text == "31% Antigravity python" && agyRow.host == nil && agyRow.launcher?.word == "Antigravity" && !agyRow.named)

        // Environment id parsing.
        #expect(CpuTop.findPaseoAgent(block("PATH=/usr/bin", "PASEO_AGENT_ID=" + idA, "OTHER=1")) == idA)
        #expect(CpuTop.findPaseoAgent(block("CLAUDE_CODE_SESSION_ID=" + sid)) == nil)

        // PaseoAgentTitles reader: loads, refreshes on rename, rescans after cooldown for newly created agents.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("paseo-titles-\(UUID().uuidString)")
        let ws = home.appendingPathComponent("agents/ws-a")
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fileA = ws.appendingPathComponent("\(idA).json")
        try Data(#"{"id":"\#(idA)","provider":"antigravity","title":"초기 제목"}"#.utf8).write(to: fileA)
        var now: TimeInterval = 100
        let reader = PaseoAgentTitles(home: home.path, clock: { now })
        #expect(reader.read(idA)?.title == "초기 제목" && reader.read(idA)?.provider == "antigravity")
        // Rename updates immediately on stamp change (size or mtime changed).
        try Data(#"{"id":"\#(idA)","provider":"antigravity","title":"바뀐 제목입니다"}"#.utf8).write(to: fileA)
        #expect(reader.read(idA)?.title == "바뀐 제목입니다")
        // New file discovered once rescan interval passes.
        let fileB = ws.appendingPathComponent("\(idB).json")
        try Data(#"{"id":"\#(idB)","provider":"codex","title":"새 에이전트"}"#.utf8).write(to: fileB)
        #expect(reader.read(idB) == nil)
        now += PaseoAgentTitles.rescanSeconds
        #expect(reader.read(idB)?.title == "새 에이전트" && reader.read(idB)?.provider == "codex")
    }

    @Test func namedSessionStartingWithRuntimeWordSetsNamed() {
        let rows = CpuTop.lines(tree(python: 50, chrome: 40, node: 20), capacity: 1000,
                                titleOf: { $0 == sid ? "python 테스트 수정" : nil }, count: 2)
        #expect(rows[0].text == "5% Claude python 테스트 수정" && rows[0].named)
        #expect(rows[1].text == "4% Google Chrome" && !rows[1].named)
    }

    @Test func paseoAgentTitlesReadInfoParentFallbackAndCycleGuard() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("paseo-readinfo-\(UUID().uuidString)")
        let ws = home.appendingPathComponent("agents/ws-p")
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        func writeAgent(id: String, provider: String, title: String, parentID: String? = nil) throws {
            var obj: [String: Any] = ["id": id, "provider": provider, "title": title]
            if let parentID { obj["labels"] = ["paseo.parent-agent-id": parentID] }
            let data = try JSONSerialization.data(withJSONObject: obj)
            try data.write(to: ws.appendingPathComponent("\(id).json"))
        }

        // Own title (trimmed).
        try writeAgent(id: "root-1", provider: "claude", title: "  상위 에이전트  ")
        // Direct child with empty title -> falls back to root-1.
        try writeAgent(id: "child-empty", provider: "antigravity", title: "", parentID: "root-1")
        // Grandchild via whitespace-only parent -> multi-hop fallback to root-1.
        try writeAgent(id: "mid-blank", provider: "codex", title: "   \n\t ", parentID: "root-1")
        try writeAgent(id: "grandchild", provider: "antigravity", title: "   ", parentID: "mid-blank")
        // Own non-empty title beats parent title.
        try writeAgent(id: "child-own", provider: "antigravity", title: " 하위 자체 제목 ", parentID: "root-1")
        // Cycle guard: cycle-a <-> cycle-b both empty.
        try writeAgent(id: "cycle-a", provider: "codex", title: "", parentID: "cycle-b")
        try writeAgent(id: "cycle-b", provider: "claude", title: "  ", parentID: "cycle-a")
        // 8-hop limit: chain-0 -> chain-1 -> ... -> chain-8 (titled) vs chain-deep -> chain-0 (9 hops).
        try writeAgent(id: "chain-8", provider: "claude", title: "8홉 조상")
        for i in stride(from: 7, through: 0, by: -1) {
            try writeAgent(id: "chain-\(i)", provider: "antigravity", title: "", parentID: "chain-\(i + 1)")
        }
        try writeAgent(id: "chain-deep", provider: "antigravity", title: "", parentID: "chain-0")

        let reader = PaseoAgentTitles(home: home.path)
        #expect(reader.readInfo("root-1") == .init(title: "상위 에이전트", provider: "claude"))
        #expect(reader.readInfo("child-empty") == .init(title: "상위 에이전트", provider: "antigravity"))
        #expect(reader.readInfo("grandchild") == .init(title: "상위 에이전트", provider: "antigravity"))
        #expect(reader.readInfo("child-own") == .init(title: "하위 자체 제목", provider: "antigravity"))
        #expect(reader.readInfo("cycle-a") == .init(title: nil, provider: "codex"))
        #expect(reader.readInfo("chain-0") == .init(title: "8홉 조상", provider: "antigravity"))
        #expect(reader.readInfo("chain-deep") == .init(title: nil, provider: "antigravity"))
        #expect(reader.readInfo("missing-id") == nil)
    }

    @Test func thresholdAboveThreePercentAndTopFourLimit() {
        #expect(CpuTop.rowCount == 4)
        #expect(CpuTop.minDisplayedPercent == 4)

        // Strictly > 3% (rounded >= 4%): 3.0% and 3.4% excluded; 3.6% (-> 4%) and 4.0% included.
        let boundary = [
            launchd,
            P(101, 1, "/usr/local/bin/at30", 30),
            P(102, 1, "/usr/local/bin/at34", 34),
            P(103, 1, "/usr/local/bin/at36", 36),
            P(104, 1, "/usr/local/bin/at40", 40),
        ]
        #expect(CpuTop.lines(boundary, capacity: 1000, titleOf: title).map(\.text) == ["4% at40", "4% at36"])
        #expect(CpuTop.line([launchd, P(101, 1, "/usr/local/bin/at30", 30), P(102, 1, "/usr/local/bin/at34", 34)],
                            capacity: 1000, titleOf: title) == nil)
        // Explicit minPercent: 0 still returns sub-4% rows when requested.
        #expect(CpuTop.lines([launchd, P(101, 1, "/usr/local/bin/at30", 30)], capacity: 1000, titleOf: title, minPercent: 0)
            .map(\.text) == ["3% at30"])

        // Top 4 limit out of 6 busy groups (5th and 6th excluded).
        let sixGroups = [
            launchd,
            P(201, 1, "/usr/local/bin/worker1", 250),
            P(202, 1, "/usr/local/bin/worker2", 180),
            P(203, 1, "/usr/local/bin/worker3", 120),
            P(204, 1, "/usr/local/bin/worker4", 90),
            P(205, 1, "/usr/local/bin/worker5", 60),
            P(206, 1, "/usr/local/bin/worker6", 45),
        ]
        let top4 = CpuTop.lines(sixGroups, capacity: 1000, titleOf: title)
        #expect(top4.map(\.text) == ["25% worker1", "18% worker2", "12% worker3", "9% worker4"])
    }

    @Test func accountantChildCpuAndRollingWindow() {
        let uid: uid_t = 501
        let timebase = mach_timebase_info_data_t(numer: 1, denom: 1)
        let cores = 10
        let tickNs: UInt64 = 1_000_000_000 // 1s tick * 10 cores = 10_000_000_000 ns capacity per tick (1% = 100ms)
        let paseoPlugin = "/Applications/Paseo.app/Contents/Frameworks/Paseo Helper (Plugin).app/Contents/MacOS/Paseo Helper (Plugin)"
        let agyPath = "/Users/u/.local/bin/agy"
        let zshPath = "/bin/zsh"
        let pyPath = "/opt/homebrew/Cellar/python@3.14/3.14.10/Frameworks/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python"
        let idA = "aaaaaaaa-1111-4000-8000-00000000000a"
        let infos: [String: CpuTop.PaseoAgentInfo] = [
            idA: .init(title: "병렬 분석", provider: "antigravity"),
        ]

        struct FakeProc {
            var pid: Int32
            var parent: Int32
            var created: Int64 = 100
            var path: String
            var v6: CpuTopSampler.V6Reading?
            var isZombie: Bool = false
            var session: String? = nil
            var paseoAgent: String? = nil
        }

        func runTick(_ acc: inout CpuTopSampler.Accountant, atNs: UInt64, abs: UInt64, procs: [FakeProc],
                     minPercent: Int = CpuTop.minDisplayedPercent) -> [CpuTop.TopRow] {
            var v6Map: [Int32: CpuTopSampler.V6Reading] = [:]
            var metaMap: [Int32: (String, String?, String?)] = [:]
            let entries = procs.map { p -> CpuTopSampler.Entry in
                if let v6 = p.v6 { v6Map[p.pid] = v6 }
                metaMap[p.pid] = (p.path, p.session, p.paseoAgent)
                return CpuTopSampler.Entry(pid: p.pid, parent: p.parent, uid: uid, created: p.created,
                                           name: (p.path as NSString).lastPathComponent, isZombie: p.isZombie)
            }
            let ingested = acc.ingest(
                atNs: atNs, sampleStartAbs: abs, uid: uid, activeProcessorCount: cores, timebase: timebase,
                entries: entries,
                rusageOf: { v6Map[$0].map(CpuTopSampler.RusageResult.ok) ?? .notFound },
                resolveNew: { metaMap[$0.pid] ?? ($0.name, nil, nil) }
            )
            guard ingested.hasDelta else { return [] }
            let byPid = CpuTop.index(ingested.procs)
            return acc.rankGroups(
                procs: ingested.procs, byPid: byPid, titleOf: title,
                codexThreadOf: { _, _, _ in nil }, paseoAgentOf: { infos[$0] },
                minPercent: minPercent
            )
        }

        // 1 & 2. Newborn (startAbstime >= lastSampleAbs) credited on first tick; pre-existing (< lastSampleAbs) NOT credited.
        do {
            var acc = CpuTopSampler.Accountant()
            let t1 = runTick(&acc, atNs: 1 * tickNs, abs: 1_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 10_000_000, startAbstime: 500), paseoAgent: idA),
            ])
            #expect(t1.isEmpty && !acc.hasReading)

            // Tick 2: pid 201 is newborn (startAbstime 1_200 >= 1_000) with 600ms (6%);
            // pid 202 is pre-existing (startAbstime 800 < 1_000) with 5_000ms historical CPU -> must NOT spike!
            let t2 = runTick(&acc, atNs: 2 * tickNs, abs: 2_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 10_000_000, startAbstime: 500), paseoAgent: idA),
                FakeProc(pid: 201, parent: 100, path: pyPath, v6: .init(cpuNs: 600_000_000, startAbstime: 1_200, bgNs: 120_000_000)),
                FakeProc(pid: 202, parent: 1, path: "/usr/local/bin/oldproc", v6: .init(cpuNs: 5_000_000_000, startAbstime: 800)),
            ])
            #expect(acc.hasReading)
            #expect(acc.lastTickUsedByPid[201] == 600_000_000)
            #expect(acc.lastTickUsedByPid[202] == 0)
            #expect(acc.tracked[201]?.recent[acc.slot] == 600_000_000)
            #expect(acc.tracked[201]?.recentBg[acc.slot] == 120_000_000)
            #expect(acc.tracked[202]?.recent[acc.slot] == 0)
            #expect(t2.map(\.text) == ["6% Paseo Antigravity 병렬 분석"])
            #expect(t2.first?.programIcon == CpuTop.appPath(pyPath).map(CpuTop.ProgramIcon.app))
            #expect(t2.first?.named == true)
        }

        // 3. Short child spawned & reaped between ticks credited 100% to parent's session; parent M6 `recent` stays self-only.
        do {
            var acc = CpuTopSampler.Accountant()
            _ = runTick(&acc, atNs: 1 * tickNs, abs: 1_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 50_000_000, childCpuNs: 100_000_000, startAbstime: 500), paseoAgent: idA),
            ])
            // Between ticks, 4 parallel workers ran 200ms each (800ms total) and exited + were reaped by pid 100.
            let t2 = runTick(&acc, atNs: 2 * tickNs, abs: 2_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 60_000_000, childCpuNs: 900_000_000, startAbstime: 500), paseoAgent: idA),
            ])
            #expect(acc.lastTickUsedByPid[100] == 810_000_000) // 10ms self + 800ms reaped children
            #expect(acc.tracked[100]?.recent[acc.slot] == 10_000_000) // M6 self-only!
            #expect(t2.map(\.text) == ["8% Paseo Antigravity 병렬 분석"])
        }

        // 4. Multi-tick child exiting & reaped -> zero double-counting (exact tail delta only).
        do {
            var acc = CpuTopSampler.Accountant()
            _ = runTick(&acc, atNs: 1 * tickNs, abs: 1_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 10_000_000, childCpuNs: 0, startAbstime: 500), paseoAgent: idA),
                FakeProc(pid: 200, parent: 100, path: pyPath, v6: .init(cpuNs: 500_000_000, childCpuNs: 0, startAbstime: 600)),
            ])
            // Tick 2: child does +1_000ms (total cumulative = 1_500ms).
            let t2 = runTick(&acc, atNs: 2 * tickNs, abs: 2_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 10_000_000, childCpuNs: 0, startAbstime: 500), paseoAgent: idA),
                FakeProc(pid: 200, parent: 100, path: pyPath, v6: .init(cpuNs: 1_500_000_000, childCpuNs: 0, startAbstime: 600)),
            ])
            #expect(acc.lastTickUsedByPid[200] == 1_000_000_000)
            #expect(t2.map(\.text) == ["10% Paseo Antigravity 병렬 분석"])

            // Tick 3: child did +200ms tail (final cumulative = 1_700ms) and exited; parent reaps it (childCpuNs = 1_700ms).
            // Already-counted child cumulative = 1_500ms -> netDeltaChild must be ONLY 200ms (not 1_700ms!).
            let t3 = runTick(&acc, atNs: 3 * tickNs, abs: 3_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 10_000_000, childCpuNs: 1_700_000_000, startAbstime: 500), paseoAgent: idA),
            ])
            #expect(acc.lastTickUsedByPid[100] == 200_000_000)
            // Latest-tick ranking: 200ms / 10_000ms = 2% (< 4% threshold), proving 1_500ms was not double-counted.
            #expect(t3.isEmpty)
            let t3Low = runTick(&acc, atNs: 4 * tickNs, abs: 4_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 210_000_000, childCpuNs: 1_700_000_000, startAbstime: 500), paseoAgent: idA),
            ], minPercent: 1)
            #expect(t3Low.map(\.text) == ["2% Paseo Antigravity 병렬 분석"])
        }

        // 5. Multi-level agy -> zsh -> worker where BOTH zsh and worker die in same tick -> ancestor walk cancels both!
        do {
            var acc = CpuTopSampler.Accountant()
            _ = runTick(&acc, atNs: 1 * tickNs, abs: 1_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 0, childCpuNs: 0, startAbstime: 100), paseoAgent: idA),
                FakeProc(pid: 110, parent: 100, path: zshPath, v6: .init(cpuNs: 100_000_000, childCpuNs: 50_000_000, startAbstime: 200)),
                FakeProc(pid: 120, parent: 110, path: pyPath, v6: .init(cpuNs: 900_000_000, childCpuNs: 0, startAbstime: 300)),
            ])
            // Tick 2: worker +300ms (final 1_200ms) -> reaped by zsh; zsh +20ms (final 120ms self, 50+1_200=1_250ms child) -> reaped by agy.
            // agy's childCpuNs jumps by 120 + 1_250 = 1_370ms.
            // Already-counted totals: zsh (100+50=150ms) + worker (900ms) = 1_050ms.
            // Exact netDeltaChild for agy = 1_370 - 1_050 = 320ms!
            _ = runTick(&acc, atNs: 2 * tickNs, abs: 2_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 0, childCpuNs: 1_370_000_000, startAbstime: 100), paseoAgent: idA),
            ])
            #expect(acc.lastTickUsedByPid[100] == 320_000_000)
        }

        // 6. Paseo Daemon reaping an exited agy agent -> "Paseo · 앱" gets 0 reap spike.
        do {
            var acc = CpuTopSampler.Accountant()
            _ = runTick(&acc, atNs: 1 * tickNs, abs: 1_000, procs: [
                FakeProc(pid: 102, parent: 1, path: paseoPlugin, v6: .init(cpuNs: 100_000_000, childCpuNs: 0, startAbstime: 100)),
                FakeProc(pid: 200, parent: 102, path: agyPath, v6: .init(cpuNs: 200_000_000, childCpuNs: 3_000_000_000, startAbstime: 200), paseoAgent: idA),
            ])
            // Tick 2: agy ran +5_000ms then exited; Paseo Daemon reaped agy (childCpuNs jumped by 8_200ms),
            // while Paseo Daemon itself used only 20ms self.
            let t2 = runTick(&acc, atNs: 2 * tickNs, abs: 2_000, procs: [
                FakeProc(pid: 102, parent: 1, path: paseoPlugin, v6: .init(cpuNs: 120_000_000, childCpuNs: 8_200_000_000, startAbstime: 100)),
            ])
            #expect(acc.lastTickUsedByPid[102] == 20_000_000) // Strictly self-only, 0 reap spike!
            #expect(t2.isEmpty) // 0.2% < 4%
        }

        // 7. Exited worker clears from displayed ranking on the very next tick while M6 2-tick elapsedWindow stays intact.
        do {
            var acc = CpuTopSampler.Accountant()
            _ = runTick(&acc, atNs: 1 * tickNs, abs: 1_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 0, startAbstime: 100), paseoAgent: idA),
                FakeProc(pid: 200, parent: 100, path: pyPath, v6: .init(cpuNs: 0, startAbstime: 200)),
            ])
            // Tick 2: worker uses 1_200ms (12% of 10_000ms single-tick capacity).
            let t2 = runTick(&acc, atNs: 2 * tickNs, abs: 2_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 0, startAbstime: 100), paseoAgent: idA),
                FakeProc(pid: 200, parent: 100, path: pyPath, v6: .init(cpuNs: 1_200_000_000, startAbstime: 200)),
            ])
            #expect(t2.map(\.text) == ["12% Paseo Antigravity 병렬 분석"])
            #expect(t2.first?.host == HostApp.paseo.bundleID && t2.first?.launcher == HostApp.antigravity.bundleID)

            // Tick 3: both worker AND agy exit completely -> latest-tick ranking clears immediately,
            // while M6's 2-tick elapsedWindow remains 2 * tickNs.
            let t3 = runTick(&acc, atNs: 3 * tickNs, abs: 3_000, procs: [])
            #expect(t3.isEmpty)
            #expect(acc.tracked.isEmpty)
            #expect(acc.elapsedWindow.reduce(0, +) == 2 * tickNs)
        }

        // 8. Zombie stays tracked until reaped; mid-loop ESRCH defers reap credit for strictly 1 tick.
        do {
            var acc = CpuTopSampler.Accountant()
            _ = runTick(&acc, atNs: 1 * tickNs, abs: 1_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 0, childCpuNs: 0, startAbstime: 100), paseoAgent: idA),
                FakeProc(pid: 200, parent: 100, path: pyPath, v6: .init(cpuNs: 1_000_000_000, startAbstime: 200)),
                FakeProc(pid: 201, parent: 100, path: pyPath, v6: .init(cpuNs: 800_000_000, startAbstime: 200)),
            ])
            // Tick 2: pid 200 is a zombie (not yet reaped); pid 201 hit mid-loop ESRCH (v6 == nil) before parent reaped it.
            _ = runTick(&acc, atNs: 2 * tickNs, abs: 2_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 0, childCpuNs: 0, startAbstime: 100), paseoAgent: idA),
                FakeProc(pid: 200, parent: 100, path: pyPath, v6: nil, isZombie: true),
                FakeProc(pid: 201, parent: 100, path: pyPath, v6: nil, isZombie: false),
            ])
            #expect(acc.tracked[200] != nil) // zombie preserved
            #expect(acc.tracked[201] == nil) // mid-loop exit retired
            #expect(acc.lastTickUsedByPid[100] == 0)

            // Tick 3: parent reaps both pid 200 (1_000ms + 50ms tail) and pid 201 (800ms + 40ms tail) => childCpuNs = 1_890ms.
            // Credit = 1_000ms (from zombie 200 reaped now) + 800ms (1-tick deferred credit from 201) = 1_800ms -> net = 90ms!
            _ = runTick(&acc, atNs: 3 * tickNs, abs: 3_000, procs: [
                FakeProc(pid: 100, parent: 1, path: agyPath, v6: .init(cpuNs: 0, childCpuNs: 1_890_000_000, startAbstime: 100), paseoAgent: idA),
            ])
            #expect(acc.lastTickUsedByPid[100] == 90_000_000)
            #expect(acc.deferredReapCredit.isEmpty)
        }
    }

    @Test func auditFixesParentOrderingEpermZombieAndPidReuse() {
        let uid: uid_t = 501
        let timebase = mach_timebase_info_data_t(numer: 1, denom: 1)
        let cores = 10
        let tickNs: UInt64 = 1_000_000_000 // 10_000_000_000 ns per tick (1% = 100ms)
        let agyPath = "/Users/u/.local/bin/agy"
        let zshPath = "/bin/zsh"
        let pyPath = "/usr/local/bin/python"

        // [B1] Parent-before-child topological ordering eliminates same-tick double-counting.
        do {
            var acc = CpuTopSampler.Accountant()
            var callOrder: [Int32] = []
            // Deliberately supply grandchild -> child -> parent in reverse order!
            let entries1 = [
                CpuTopSampler.Entry(pid: 300, parent: 200, uid: uid, created: 100, name: "python"),
                CpuTopSampler.Entry(pid: 200, parent: 100, uid: uid, created: 100, name: "zsh"),
                CpuTopSampler.Entry(pid: 100, parent: 1, uid: uid, created: 100, name: "agy"),
            ]
            let paths: [Int32: String] = [100: agyPath, 200: zshPath, 300: pyPath]
            let r1: [Int32: CpuTopSampler.RusageResult] = [
                100: .ok(.init(cpuNs: 0, childCpuNs: 0, startAbstime: 100)),
                200: .ok(.init(cpuNs: 0, childCpuNs: 0, startAbstime: 200)),
                300: .ok(.init(cpuNs: 1_000_000_000, childCpuNs: 0, startAbstime: 300)),
            ]
            _ = acc.ingest(
                atNs: 1 * tickNs, sampleStartAbs: 1_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                entries: entries1,
                rusageOf: { pid in callOrder.append(pid); return r1[pid]! },
                resolveNew: { (paths[$0.pid]!, nil, nil) }
            )
            #expect(callOrder == [100, 200, 300], "parents must always be sampled before descendants")

            // Tick 2: parent 200 is read FIRST (childCpuNs still 0); then child 300 exits & is reaped before rusage(300)
            // -> rusage(300) returns .notFound with isZombieNow == false. Next tick 200 sees 1_000ms + 50ms tail -> net 50ms!
            callOrder.removeAll()
            let r2: [Int32: CpuTopSampler.RusageResult] = [
                100: .ok(.init(cpuNs: 0, childCpuNs: 0, startAbstime: 100)),
                200: .ok(.init(cpuNs: 0, childCpuNs: 0, startAbstime: 200)),
                300: .notFound,
            ]
            _ = acc.ingest(
                atNs: 2 * tickNs, sampleStartAbs: 2_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                entries: entries1,
                rusageOf: { pid in callOrder.append(pid); return r2[pid]! },
                isZombieNow: { _ in false },
                resolveNew: { (paths[$0.pid]!, nil, nil) }
            )
            #expect(callOrder == [100, 200, 300])
            #expect(acc.lastTickUsedByPid[200] == 0)

            let entries3 = [
                CpuTopSampler.Entry(pid: 200, parent: 100, uid: uid, created: 100, name: "zsh"),
                CpuTopSampler.Entry(pid: 100, parent: 1, uid: uid, created: 100, name: "agy"),
            ]
            let r3: [Int32: CpuTopSampler.RusageResult] = [
                100: .ok(.init(cpuNs: 0, childCpuNs: 0, startAbstime: 100)),
                200: .ok(.init(cpuNs: 0, childCpuNs: 1_050_000_000, startAbstime: 200)),
            ]
            _ = acc.ingest(
                atNs: 3 * tickNs, sampleStartAbs: 3_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                entries: entries3,
                rusageOf: { r3[$0]! },
                resolveNew: { (paths[$0.pid]!, nil, nil) }
            )
            #expect(acc.lastTickUsedByPid[200] == 50_000_000, "reap reconciliation must credit exact 50ms tail with zero double-count")
            #expect(acc.deferredReapCredit.isEmpty)
        }

        // [B2.1] EPERM failure must NOT drop tracked state or emit bogus reap credit.
        do {
            var acc = CpuTopSampler.Accountant()
            let entries = [
                CpuTopSampler.Entry(pid: 100, parent: 1, uid: uid, created: 100, name: "agy"),
                CpuTopSampler.Entry(pid: 200, parent: 100, uid: uid, created: 100, name: "python"),
            ]
            let r1: [Int32: CpuTopSampler.RusageResult] = [
                100: .ok(.init(cpuNs: 0, childCpuNs: 0, startAbstime: 100)),
                200: .ok(.init(cpuNs: 5_000_000_000, childCpuNs: 0, startAbstime: 200)),
            ]
            _ = acc.ingest(atNs: 1 * tickNs, sampleStartAbs: 1_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                           entries: entries, rusageOf: { r1[$0]! }, resolveNew: { ($0.pid == 100 ? agyPath : pyPath, nil, nil) })

            // Tick 2: child 200 returns EPERM; parent 100 spawns & reaps an unrelated 800ms short child.
            let r2: [Int32: CpuTopSampler.RusageResult] = [
                100: .ok(.init(cpuNs: 0, childCpuNs: 800_000_000, startAbstime: 100)),
                200: .error(EPERM),
            ]
            _ = acc.ingest(atNs: 2 * tickNs, sampleStartAbs: 2_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                           entries: entries, rusageOf: { r2[$0]! }, resolveNew: { ($0.pid == 100 ? agyPath : pyPath, nil, nil) })
            #expect(acc.tracked[200] != nil, "EPERM must keep child in tracked")
            #expect(acc.deferredReapCredit.isEmpty, "EPERM must never emit deferred reap credit")
            #expect(acc.lastTickUsedByPid[100] == 800_000_000, "EPERM must never eat sibling short-child CPU")
        }

        // [B2.2] Mid-loop zombie (ESRCH + isZombieNow == true) waits 3 ticks without eating sibling short children,
        // then reconciles cleanly on reap with zero double-counting.
        do {
            var acc = CpuTopSampler.Accountant()
            let bothEntries = [
                CpuTopSampler.Entry(pid: 100, parent: 1, uid: uid, created: 100, name: "agy"),
                CpuTopSampler.Entry(pid: 200, parent: 100, uid: uid, created: 100, name: "python"),
            ]
            let r1: [Int32: CpuTopSampler.RusageResult] = [
                100: .ok(.init(cpuNs: 0, childCpuNs: 0, startAbstime: 100)),
                200: .ok(.init(cpuNs: 5_000_000_000, childCpuNs: 0, startAbstime: 200)),
            ]
            _ = acc.ingest(atNs: 1 * tickNs, sampleStartAbs: 1_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                           entries: bothEntries, rusageOf: { r1[$0]! }, resolveNew: { ($0.pid == 100 ? agyPath : pyPath, nil, nil) })

            // Tick 2: pid 200 turns zombie mid-loop (snapshot saw !isZombie, rusage returns ESRCH, isZombieNow == true).
            // Meanwhile parent 100 reaps a separate 800ms sibling child.
            let r2: [Int32: CpuTopSampler.RusageResult] = [
                100: .ok(.init(cpuNs: 0, childCpuNs: 800_000_000, startAbstime: 100)),
                200: .notFound,
            ]
            _ = acc.ingest(atNs: 2 * tickNs, sampleStartAbs: 2_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                           entries: bothEntries, rusageOf: { r2[$0]! }, isZombieNow: { $0 == 200 },
                           resolveNew: { ($0.pid == 100 ? agyPath : pyPath, nil, nil) })
            #expect(acc.tracked[200] != nil, "mid-loop zombie stays tracked")
            #expect(acc.deferredReapCredit.isEmpty)
            #expect(acc.lastTickUsedByPid[100] == 800_000_000, "waiting zombie must NOT eat sibling 800ms child")

            // Ticks 3 & 4: pid 200 remains zombie; parent reaps another 600ms sibling on tick 3.
            let zombieEntries = [
                CpuTopSampler.Entry(pid: 100, parent: 1, uid: uid, created: 100, name: "agy"),
                CpuTopSampler.Entry(pid: 200, parent: 100, uid: uid, created: 100, name: "python", isZombie: true),
            ]
            _ = acc.ingest(atNs: 3 * tickNs, sampleStartAbs: 3_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                           entries: zombieEntries,
                           rusageOf: { _ in .ok(.init(cpuNs: 0, childCpuNs: 1_400_000_000, startAbstime: 100)) },
                           resolveNew: { ($0.pid == 100 ? agyPath : pyPath, nil, nil) })
            #expect(acc.lastTickUsedByPid[100] == 600_000_000)
            _ = acc.ingest(atNs: 4 * tickNs, sampleStartAbs: 4_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                           entries: zombieEntries,
                           rusageOf: { _ in .ok(.init(cpuNs: 0, childCpuNs: 1_400_000_000, startAbstime: 100)) },
                           resolveNew: { ($0.pid == 100 ? agyPath : pyPath, nil, nil) })
            #expect(acc.tracked[200] != nil)

            // Tick 5 (tick +3 after zombie): parent finally reaps pid 200 (5_000ms historical + 120ms tail => +5_120ms).
            _ = acc.ingest(atNs: 5 * tickNs, sampleStartAbs: 5_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                           entries: [CpuTopSampler.Entry(pid: 100, parent: 1, uid: uid, created: 100, name: "agy")],
                           rusageOf: { _ in .ok(.init(cpuNs: 0, childCpuNs: 6_520_000_000, startAbstime: 100)) },
                           resolveNew: { _ in (agyPath, nil, nil) })
            #expect(acc.tracked[200] == nil)
            #expect(acc.lastTickUsedByPid[100] == 120_000_000, "historical 5s credit cancels cleanly on late reap")
        }

        // [M1] PID reuse with different `created` inside the 4s window stays in separate group keys.
        do {
            var acc = CpuTopSampler.Accountant()
            let e1 = [CpuTopSampler.Entry(pid: 777, parent: 1, uid: uid, created: 100, name: "workerA")]
            _ = acc.ingest(atNs: 1 * tickNs, sampleStartAbs: 1_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                           entries: e1, rusageOf: { _ in .ok(.init(cpuNs: 0, startAbstime: 500)) },
                           resolveNew: { _ in ("/usr/local/bin/workerA", nil, nil) })

            // Tick 2: PID 777 (created=100) uses 1_200ms (12% of 1-tick capacity).
            let ing2 = acc.ingest(atNs: 2 * tickNs, sampleStartAbs: 2_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                                  entries: e1, rusageOf: { _ in .ok(.init(cpuNs: 1_200_000_000, startAbstime: 500)) },
                                  resolveNew: { _ in ("/usr/local/bin/workerA", nil, nil) })
            let rows2 = acc.rankGroups(procs: ing2.procs, byPid: CpuTop.index(ing2.procs), titleOf: title,
                                       codexThreadOf: { _, _, _ in nil }, paseoAgentOf: { _ in nil })
            #expect(rows2.map(\.text) == ["12% workerA"])

            // Tick 3: PID 777 is reused by workerB (created=200, newborn) using 800ms (8% of single-tick capacity).
            let e3 = [CpuTopSampler.Entry(pid: 777, parent: 1, uid: uid, created: 200, name: "workerB")]
            let ing3 = acc.ingest(atNs: 3 * tickNs, sampleStartAbs: 3_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                                  entries: e3, rusageOf: { _ in .ok(.init(cpuNs: 800_000_000, startAbstime: 2_500)) },
                                  resolveNew: { _ in ("/usr/local/bin/workerB", nil, nil) })
            let rows3 = acc.rankGroups(procs: ing3.procs, byPid: CpuTop.index(ing3.procs), titleOf: title,
                                       codexThreadOf: { _, _, _ in nil }, paseoAgentOf: { _ in nil })
            #expect(acc.tracked[777]?.created == 200 && acc.tracked[777]?.path == "/usr/local/bin/workerB",
                    "reused PID with different created timestamp must replace the retired tracked entry cleanly")
            #expect(rows3.map(\.text) == ["8% workerB"])
        }
    }

    @Test func systemCpuParsingFilteringAndDeltas() {
        // 1. Parse Darwin ps TIME format (total minutes:seconds.hundredths, including > 59 minutes).
        let psOut = """
              1     0   146:25.48
            173    88  1913:05.91
            267   308     0:00.00
            882   308    57:02.78
              0     0    10:00.00
            900     0    1:60.00
            901     0    1:05.100
            902     0    1:5.10
            903     0  200000000:00.00
            904     0    bad
            """
        let parsed = CpuTopSampler.SystemCPU.parse(psOut)
        #expect(parsed.count == 4)
        #expect(parsed[1]?.uid == 0 && parsed[1]?.ns == ((146 * 60 + 25) * 100 + 48) * 10_000_000)
        #expect(parsed[173]?.uid == 88 && parsed[173]?.ns == ((1913 * 60 + 5) * 100 + 91) * 10_000_000)
        #expect(parsed[267]?.uid == 308 && parsed[267]?.ns == 0)
        #expect(parsed[882]?.uid == 308 && parsed[882]?.ns == ((57 * 60 + 2) * 100 + 78) * 10_000_000)

        // 2. Service filter includes system accounts (< 500) and excludes self, other user accounts (>= 500), pid 0, zombies.
        let myUid: uid_t = 501
        let filterSamples = [
            CpuTopSampler.Entry(pid: 0, parent: 0, uid: 0, created: 1, name: "kernel_task"),
            CpuTopSampler.Entry(pid: 1, parent: 0, uid: 0, created: 1, name: "launchd"),
            CpuTopSampler.Entry(pid: 130, parent: 1, uid: 0, created: 10, name: "mds"),
            CpuTopSampler.Entry(pid: 173, parent: 1, uid: 88, created: 10, name: "WindowServer"),
            CpuTopSampler.Entry(pid: 267, parent: 1, uid: 308, created: 10, name: "mds_stores"),
            CpuTopSampler.Entry(pid: 300, parent: 1, uid: 89, created: 10, name: "mdworker_shared", isZombie: true),
            CpuTopSampler.Entry(pid: 400, parent: 1, uid: 0, created: 10, name: ""),
            CpuTopSampler.Entry(pid: 500, parent: 1, uid: myUid, created: 10, name: "Chrome"),
            CpuTopSampler.Entry(pid: 600, parent: 1, uid: 502, created: 10, name: "mdbulkimport"),
        ]
        let kept = filterSamples.filter { CpuTopSampler.SystemCPU.isService($0, uid: myUid) }.map(\.pid)
        #expect(kept == [1, 130, 173, 267])

        // 3. Delta accounting: Spotlight aggregation, newborn credit, pre-existing no-spike, PID/UID mismatch, clamp, ps failure reset.
        var sys = CpuTopSampler.SystemCPU()
        let e1 = [
            CpuTopSampler.Entry(pid: 130, parent: 1, uid: 0, created: 100, name: "mds"),
            CpuTopSampler.Entry(pid: 267, parent: 1, uid: 308, created: 100, name: "mds_stores"),
            CpuTopSampler.Entry(pid: 173, parent: 1, uid: 88, created: 100, name: "WindowServer"),
        ]
        let t1 = sys.sample(entries: e1, uid: myUid, startMicros: 1_000_000) { _ in
            "130 0 10:00.00\n267 308 20:00.00\n173 88 5:00.00\n"
        }
        #expect(t1.isEmpty)

        // Tick 2: mds +1.50s, mds_stores +2.50s, newborn mdworker_shared (created in [1_000_000, 3_000_000]) +1.00s -> Spotlight 5.00s;
        // pre-existing unseen daemon (created=50 < 1_000_000) with 99:00.00 must NOT spike;
        // WindowServer +0.80s; PID 700 has mismatched uid in ps output -> ignored.
        let e2 = e1 + [
            CpuTopSampler.Entry(pid: 401, parent: 1, uid: 89, created: 1_500_000, name: "mdworker_shared"),
            CpuTopSampler.Entry(pid: 402, parent: 1, uid: 0, created: 50, name: "backupd"),
            CpuTopSampler.Entry(pid: 700, parent: 1, uid: 89, created: 1_500_000, name: "mdworker"),
        ]
        let t2 = sys.sample(entries: e2, uid: myUid, startMicros: 3_000_000, maxDelta: 10_000_000_000) { _ in
            """
            130 0 10:01.50
            267 308 20:02.50
            173 88 5:00.80
            401 89 0:01.00
            402 0 99:00.00
            700 0 0:05.00
            """
        }
        #expect(t2["Spotlight"] == 5_000_000_000)
        #expect(t2["WindowServer"] == 800_000_000)
        #expect(t2["backupd"] == nil)

        // Tick 3: PID 401 reused with newer `created` (2_000_000 -> 3_500_000) + maxDelta clamp (3.00s clamped to 1.50s).
        let e3 = [
            CpuTopSampler.Entry(pid: 401, parent: 1, uid: 89, created: 3_500_000, name: "mdbulkimport"),
        ]
        let t3 = sys.sample(entries: e3, uid: myUid, startMicros: 5_000_000, maxDelta: 1_500_000_000) { _ in
            "401 89 0:03.00\n"
        }
        #expect(t3["Spotlight"] == 1_500_000_000)

        // Tick 4: ps fails (empty output) -> resets baseline so Tick 5 does NOT emit a 2-tick double spike.
        let t4 = sys.sample(entries: e1, uid: myUid, startMicros: 7_000_000) { _ in "" }
        #expect(t4.isEmpty)
        let t5 = sys.sample(entries: e1, uid: myUid, startMicros: 9_000_000) { _ in
            "130 0 10:09.00\n267 308 20:09.00\n173 88 5:09.00\n"
        }
        #expect(t5.isEmpty)
    }

    @Test func rankGroupsMergesSystemAndUserSpotlightAndRanksWithApps() {
        let uid: uid_t = 501
        let timebase = mach_timebase_info_data_t(numer: 1, denom: 1)
        let cores = 10
        let tickNs: UInt64 = 1_000_000_000 // 10_000_000_000 ns capacity per tick (1% = 100ms)
        var acc = CpuTopSampler.Accountant()

        let mdWorkerPath = "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/Metadata.framework/Versions/A/Support/mdworker_shared"
        let knowledgePath = "/usr/libexec/spotlightknowledged.updater"
        let spotlightAppPath = "/System/Library/CoreServices/Spotlight.app/Contents/MacOS/Spotlight"
        let fakeMdsPath = "/Users/u/bin/mds"
        let chromePath = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

        let entries = [
            CpuTopSampler.Entry(pid: 10, parent: 1, uid: uid, created: 100, name: "mdworker_shared"),
            CpuTopSampler.Entry(pid: 11, parent: 1, uid: uid, created: 100, name: "spotlightknowled"),
            CpuTopSampler.Entry(pid: 12, parent: 1, uid: uid, created: 100, name: "Spotlight"),
            CpuTopSampler.Entry(pid: 13, parent: 1, uid: uid, created: 100, name: "mds"),
            CpuTopSampler.Entry(pid: 14, parent: 1, uid: uid, created: 100, name: "Google Chrome"),
        ]
        let paths: [Int32: String] = [
            10: mdWorkerPath, 11: knowledgePath, 12: spotlightAppPath, 13: fakeMdsPath, 14: chromePath,
        ]
        let zero: [Int32: CpuTopSampler.RusageResult] = Dictionary(
            uniqueKeysWithValues: entries.map { ($0.pid, .ok(.init(cpuNs: 0, startAbstime: 100))) }
        )
        _ = acc.ingest(atNs: 1 * tickNs, sampleStartAbs: 1_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                       entries: entries, rusageOf: { zero[$0]! }, resolveNew: { (paths[$0.pid]!, nil, nil) })

        // Tick 2:
        // - System Spotlight (mds + mds_stores): 3_500ms (35%)
        // - User Apple mdworker_shared: 1_000ms (10%) + spotlightknowledged.updater: 500ms (5%) + Spotlight.app: 500ms (5%)
        //   => merged Spotlight total = 5_500ms (55%) as a SINGLE row!
        // - System WindowServer: 1_200ms (12%)
        // - User Chrome: 700ms (7%)
        // - User /Users/u/bin/mds (non-Apple binary named "mds"): 600ms (6%) -> must NOT merge into Spotlight!
        // - System coreaudiod: 300ms (3%) -> below 4% threshold, omitted.
        let r2: [Int32: CpuTopSampler.RusageResult] = [
            10: .ok(.init(cpuNs: 1_000_000_000, startAbstime: 100)),
            11: .ok(.init(cpuNs: 500_000_000, startAbstime: 100)),
            12: .ok(.init(cpuNs: 500_000_000, startAbstime: 100)),
            13: .ok(.init(cpuNs: 600_000_000, startAbstime: 100)),
            14: .ok(.init(cpuNs: 700_000_000, startAbstime: 100)),
        ]
        let ing2 = acc.ingest(atNs: 2 * tickNs, sampleStartAbs: 2_000, uid: uid, activeProcessorCount: cores, timebase: timebase,
                              entries: entries, rusageOf: { r2[$0]! }, resolveNew: { (paths[$0.pid]!, nil, nil) })
        let rows = acc.rankGroups(
            procs: ing2.procs, byPid: CpuTop.index(ing2.procs), titleOf: title,
            codexThreadOf: { _, _, _ in nil }, paseoAgentOf: { _ in nil },
            systemCPU: [
                "Spotlight": 3_500_000_000,
                "WindowServer": 1_200_000_000,
                "coreaudiod": 300_000_000,
            ]
        )
        #expect(rows.map(\.text) == [
            "55% Spotlight",
            "12% WindowServer",
            "7% Google Chrome",
            "6% mds",
        ])
        #expect(rows[0].programIcon == .builtIn(.spotlight) && rows[0].host == nil && rows[0].launcher == nil && !rows[0].sessionBadge)
        #expect(rows[1].programIcon == nil && rows[3].programIcon == nil)
        #expect(rows[2].programIcon == .app("/Applications/Google Chrome.app") && !rows[2].named)
    }

    @Test func liveReading() {
        let live = CpuTopSampler()
        #expect(live.sample().isEmpty)
        #expect(!live.hasReading)
        let spin = Date()
        var x = 0.0
        while Date().timeIntervalSince(spin) < 0.3 { x += sin(x) }
        let second = live.sample()
        #expect(live.hasReading)
        #expect(!second.isEmpty, "\(x)")
        #expect(second.allSatisfy { $0.text.range(of: #"^\d+% \S.*?( · .+)?$"#, options: .regularExpression) != nil }, "\(second.map(\.text))")
        live.forget()
        #expect(!live.hasReading)
    }

    /// Live integration: 4 short-lived parallel children (~200ms CPU each) that exit and are reaped BEFORE `live.sample()`
    /// runs must still be captured into the parent process's group via `ri_child_*` accounting.
    @Test func liveShortLivedParallelChildrenCaptured() throws {
        let live = CpuTopSampler()
        #expect(live.sample().isEmpty)
        #expect(!live.hasReading)

        var children: [Process] = []
        for _ in 0..<4 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            p.arguments = ["-MTime::HiRes=time", "-e", "$t=time; $s=0; while(time-$t < 0.22){ $s += 1 }"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            children.append(p)
        }
        for p in children { p.waitUntilExit() }

        // All 4 children have already exited and been reaped before `live.sample()` executes.
        let rows = live.sample()
        #expect(live.hasReading)
        #expect(live.lastTickUsed(for: getpid()) > 250_000_000,
                "Expected parent PID \(getpid()) to capture reaped 4-way parallel child CPU, got \(live.lastTickUsed(for: getpid())) ns")
        #expect(!rows.isEmpty, "Expected non-empty top rows after 4-way parallel child burst")
        #expect(rows.count <= CpuTop.rowCount)
    }
}

@Suite struct MeterReadings {
    @Test func cpuShareInWholePercents() {
        #expect(CpuLoad.between((100, 1000), (150, 1100)) == 0.5)
        #expect(CpuLoad.between((100, 1000), (100, 1000)) == nil)
        #expect(CpuLoad.between((0, 0), (200, 200)) == 0)
        #expect(MeterFormat.percent(0.426) == 43 && MeterFormat.percent(1.3) == 100 && MeterFormat.percent(nil) == nil)
    }

    @Test func liveCpuAndMemory() {
        let load = CpuLoad()
        #expect(load.sample() == nil)
        var reading: Double?
        for _ in 0..<20 where reading == nil { Thread.sleep(forTimeInterval: 0.1); reading = load.sample() }
        #expect(reading.map { $0 >= 0 && $0 <= 1 } == true)
        #expect(MemoryUse.read().map { $0 > 0 && $0 <= 1 } == true)
    }

    /// Memory in use: total less available (Activity Monitor's "Memory Used" on a Mac).
    @Test func memoryShare() {
        #expect(MemoryUse.fraction(internalPages: 600, purgeable: 100, wired: 200, compressed: 100, pageSize: 16384, total: 1600 * 16384) == 0.5)
        #expect(MemoryUse.fraction(internalPages: 1, purgeable: 0, wired: 0, compressed: 0, pageSize: 1, total: 0) == nil)
        #expect(MemoryUse.fraction(internalPages: 900, purgeable: 0, wired: 900, compressed: 0, pageSize: 1, total: 1000) == 1)
    }

    /// The third bar: Windows fills it with the card's fan and puts its temperature at the foot; the Mac fills it with
    /// the GPU's use and shows that percent (a temperature, when one is read, still goes at the foot as `35°`).
    @Test func gpuBar() {
        #expect(GpuReading.label(GpuReading(use: 30, temp: 35)) == "35°" && GpuReading.label(nil) == "—")
        #expect(GpuReading.label(GpuReading(use: 40)) == "40" && GpuReading.label(GpuReading(use: nil)) == "—")
        #expect(GpuReading(use: 30).fill == 0.3 && GpuReading(use: 120).fill == 1 && GpuReading(use: nil, temp: 50).fill == nil)
        #expect(GpuUse.parse(["Device Utilization %": 39, "Renderer Utilization %": 38]) == 39)
        #expect(GpuUse.parse(["In use system memory": 1]) == nil)
        let live = GpuUse.read()
        #expect(live == nil || live!.use.map { (0...100).contains($0) } == true)
    }

    @Test func metersStartOff() {
        #expect(!TurnPresentation.create(nil).cpuMeter)
    }

    @Test func hardwareCpuShortName() {
        #expect(MeterHardware.cpuShortName(nil) == nil)
        #expect(MeterHardware.cpuShortName("") == nil)
        #expect(MeterHardware.cpuShortName("   \n\t ") == nil)
        #expect(MeterHardware.cpuShortName("CPU @ 3.00GHz") == nil)
        // Apple Silicon
        #expect(MeterHardware.cpuShortName("Apple M6") == "M6")
        #expect(MeterHardware.cpuShortName("Apple M4 Pro") == "M4 Pro")
        #expect(MeterHardware.cpuShortName("Apple M3 Max") == "M3 Max")
        #expect(MeterHardware.cpuShortName("Apple M2 Ultra") == "M2 Ultra")
        #expect(MeterHardware.cpuShortName("  apple M1  ") == "M1")
        // Intel Core
        #expect(MeterHardware.cpuShortName("Intel(R) Core(TM) i7-13700K CPU @ 3.40GHz") == "i7-13700K")
        #expect(MeterHardware.cpuShortName("Intel(R) Core(TM) i9-9980HK CPU @ 2.40GHz") == "i9-9980HK")
        #expect(MeterHardware.cpuShortName("Intel(R) Core(TM) Ultra 9 285K") == "Ultra 9")
        #expect(MeterHardware.cpuShortName("Intel(R) Core(TM) Ultra 7 155H CPU @ 1.40GHz") == "Ultra 7")
        // AMD Ryzen
        #expect(MeterHardware.cpuShortName("AMD Ryzen 9 9950X 16-Core Processor") == "9950X")
        #expect(MeterHardware.cpuShortName("AMD Ryzen 7 7800X3D 8-Core Processor") == "7800X3D")
        #expect(MeterHardware.cpuShortName("AMD Ryzen 5 7600X 6-Core Processor") == "7600X")
        #expect(MeterHardware.cpuShortName("AMD Ryzen 5 7530U with Radeon Graphics") == "7530U")
        #expect(MeterHardware.cpuShortName("AMD Ryzen 7 PRO 7840U w/ Radeon 780M Graphics") == "7840U")
        #expect(MeterHardware.cpuShortName("AMD Ryzen Threadripper PRO 7995WX") == "7995WX")
        #expect(MeterHardware.cpuShortName("AMD Ryzen AI 9 HX 370 w/ Radeon 890M") == "HX 370")
        #expect(MeterHardware.cpuShortName("AMD Ryzen AI 9 HX PRO 375 w/ Radeon 890M") == "HX 375")
        #expect(MeterHardware.cpuShortName("AMD Ryzen AI Max+ PRO 395") == "395")
        #expect(MeterHardware.cpuShortName("AMD Ryzen AI 7 PRO 360") == "360")
        // Generic fallback
        #expect(MeterHardware.cpuShortName("Qualcomm Snapdragon X Elite 12-Core Processor @ 3.80GHz") == "Qualcomm Snapdragon X Elite")
        #expect(MeterHardware.cpuShortName("Custom(R) Chip(TM) 4-Core CPU @ 2.00GHz") == "Custom Chip")
    }

    @Test func hardwareRamCapacityLabel() {
        #expect(MeterHardware.ramCapacityLabel(0) == nil)
        #expect(MeterHardware.ramCapacityLabel(100_000_000) == nil)
        #expect(MeterHardware.ramCapacityLabel(17_179_869_184) == "16GB")
        #expect(MeterHardware.ramCapacityLabel(34_359_738_368) == "32GB")
        #expect(MeterHardware.ramCapacityLabel(137_438_953_472) == "128GB")
        #expect(MeterHardware.ramCapacityLabel(1_099_511_627_776) == "1TB")
        #expect(MeterHardware.ramCapacityLabel(1_649_267_441_664) == "1536GB")
        #expect(MeterHardware.ramCapacityLabel(2_199_023_255_552) == "2TB")
    }

    @Test func hardwareLiveBrandAndLabels() {
        let brand = MeterHardware.readCpuBrand()
        #expect(brand != nil && !brand!.isEmpty && !brand!.contains("\0"))
        let labels = MeterHardware.labels
        #expect(labels.count == 3)
        #expect(labels[0] == (MeterHardware.cpuShortName(brand) ?? "CPU"))
        #expect(labels[1] == (MeterHardware.ramCapacityLabel(ProcessInfo.processInfo.physicalMemory) ?? "RAM"))
        #expect(labels[2] == "GPU")
    }
}

/// The meters' row (AutoCapsuleChecks "Meters", "Long model name", "Short turn line"), at this Mac's sizes: ring disc
/// 60, margin 2, capsule radius 10, "100" 27 wide.
@Suite struct MeterRowLayout {
    let disc: CGFloat = 60, margin: CGFloat = 2, radius: CGFloat = 10, number: CGFloat = 27

    @Test func barsSevenToEightWithBarGapAndRowHeight() {
        let plan = MeterRow.plan(width: 360, disc: disc, margin: margin, radius: radius, numberWidth: number, ring: disc, note: 70, full: 70, broken: nil)
        let bars = plan.bars
        let gap = MeterRow.barGap(margin: margin)
        #expect(gap == margin + 1)
        #expect(bars.count == 3 && plan.width == 360 && plan.note == 70)
        let bar = bars[0]
        #expect(bar.height == disc - 4 * margin)
        #expect(bar.width * 8 <= bar.height * 7 + 8 && bar.width * 2 >= bar.height)
        #expect(bar.minX == 6 && bar.minY == MeterRow.barTopPadding && bar.maxY < disc)
        #expect(bars[1] == bar.offsetBy(dx: bar.width + gap, dy: 0) && bars[2] == bars[1].offsetBy(dx: bar.width + gap, dy: 0))
        #expect(bars[2].maxX < 360 - disc - 70)
        // Clear of the rounded corner: the first bar's top-left corner is inside the arc.
        #expect(bar.minX >= 2 * margin)
        // Row height includes top padding, bar height, caption gap, ceiled caption height and bottom padding.
        #expect(MeterRow.rowHeight(disc: disc, margin: margin, captionHeight: 12.2, baseGap: 4) == 81)
        #expect(MeterRow.rowHeight(disc: disc, margin: margin, captionHeight: 0, baseGap: 10) == 70)
    }

    @Test func narrowedNeverBelowTheNumberLastDroppedFirst() {
        let row = MeterRow.bars(disc: disc, margin: margin, radius: radius, numberWidth: number, room: 60)
        #expect(row[0].width == number + 2 * margin)
        let shown = MeterRow.shown(row, margin: margin, note: 0, ring: disc, width: 160)
        #expect(shown == 2)
        #expect(MeterRow.shown(row, margin: margin, note: 0, ring: disc, width: 1000) == 3)
    }

    /// 2026-11-15 ("잘린다 막대그래프가"): a long model name goes on two lines and all three bars stay, clear of it.
    @Test func longModelNameBroken() {
        let plan = MeterRow.plan(width: 300, disc: disc, margin: margin, radius: radius, numberWidth: number, ring: disc, note: 140, full: 140, broken: 85)
        #expect(plan.bars.count == 3 && plan.broken && plan.note == 85 && plan.width == 300)
        #expect(plan.bars[2].maxX + 2 * margin + plan.note + disc <= plan.width)
    }

    /// 2026-11-16 ("CPU어디감"): a short turn line under a long name: the capsule widens so all three bars, the ring's
    /// lines (broken when narrower) and the ring stay.
    @Test func shortTurnLineWidens() {
        let plan = MeterRow.plan(width: 180, disc: disc, margin: margin, radius: radius, numberWidth: number, ring: disc, note: 85, full: 140, broken: 85)
        #expect(plan.bars.count == 3 && plan.width == 254 && plan.note == 85 && plan.broken)
        #expect(plan.bars[2].maxX + 2 * margin + plan.note + disc <= plan.width)
    }

    /// A waiting capsule (no ring) keeps all three bars with symmetric right margin `max(6, 2 * margin)`.
    @Test func noRingKeepsTheBarsWithSymmetricRightMargin() {
        let rightPad = max(6, 2 * margin)
        for startWidth: CGFloat in [150, 148, 156] {
            let plan = MeterRow.plan(width: startWidth, disc: disc, margin: margin, radius: radius, numberWidth: number, ring: 0, note: 0, full: 0, broken: nil)
            #expect(plan.bars.count == 3 && plan.note == 0 && plan.width == startWidth)
            #expect(plan.width - plan.bars[2].maxX >= rightPad)
        }
        // Narrow waiting capsule widens to fit all three bars with symmetric left/right 6pt margins.
        let narrow = MeterRow.plan(width: 100, disc: disc, margin: margin, radius: radius, numberWidth: number, ring: 0, note: 0, full: 0, broken: nil)
        #expect(narrow.bars.count == 3 && narrow.note == 0)
        #expect(narrow.bars[0].minX == rightPad && narrow.width - narrow.bars[2].maxX == rightPad)
        #expect(MeterRow.topLineHeight(labelLine: 16, margin: margin) == CGFloat(70))
        #expect(MeterRow.topLineHeight(labelLine: 16, margin: margin, rows: 0) == CGFloat(0))
        #expect(MeterRow.topLineHeight(labelLine: 16, margin: margin, rows: -1) == CGFloat(0))
        #expect(MeterRow.topLineHeight(labelLine: 16, margin: margin, rows: 1) == CGFloat(22))
        #expect(MeterRow.topLineHeight(labelLine: 16, margin: margin, rows: 2) == CGFloat(38))
        #expect(MeterRow.topLineHeight(labelLine: 16, margin: margin, rows: 3) == CGFloat(54))
        #expect(MeterRow.topLineHeight(labelLine: 16, margin: margin, rows: 4) == CGFloat(70))
    }

    @Test func shownToleratesFloatingPointRoundingError() {
        let row = MeterRow.bars(disc: disc, margin: margin, radius: radius, numberWidth: 27.3, room: 0)
        let right: CGFloat = 2 * margin
        let note: CGFloat = 85.1
        let exactWidth = row[2].maxX + right + note + disc
        // Simulate ~1e-13 IEEE 754 rounding deficit after widening: third bar must not be dropped.
        #expect(MeterRow.shown(row, margin: margin, note: note, ring: disc, width: exactWidth - 1e-13) == 3)
        // Genuine overflow still drops the third bar.
        #expect(MeterRow.shown(row, margin: margin, note: note, ring: disc, width: exactWidth - 0.01) == 2)

        // Fractional inputs through plan() widening always retain all 3 bars.
        for numberWidth: CGFloat in [27.1, 27.3, 27.7] {
            for noteWidth: CGFloat in [85.1, 85.3, 85.7] {
                let plan = MeterRow.plan(width: 180.2, disc: disc, margin: margin, radius: radius,
                                         numberWidth: numberWidth, ring: disc, note: noteWidth, full: 140.3, broken: noteWidth)
                #expect(plan.bars.count == 3)
            }
        }
    }

    @Test func meterStateVisuallyEqualComparesRoundedPercentsAndRows() {
        let rowA = CpuTop.TopRow("12% python")
        let rowB = CpuTop.TopRow("14% python")
        let base = MeterState(cpu: 0.251, ram: 0.504, gpu: GpuReading(use: 34), rows: [rowA], captions: ["M6", "32GB", "GPU"])

        // Different raw floats that round to the exact same whole percents are visually equal.
        let sameRounded = MeterState(cpu: 0.254, ram: 0.496, gpu: GpuReading(use: 34), rows: [rowA], captions: ["M6", "32GB", "GPU"])
        #expect(base != sameRounded)
        #expect(base.visuallyEqual(to: sameRounded))

        // Percent crossing boundary -> not visually equal.
        var cpuChanged = base
        cpuChanged.cpu = 0.256
        #expect(!base.visuallyEqual(to: cpuChanged))

        var ramChanged = base
        ramChanged.ram = 0.515
        #expect(!base.visuallyEqual(to: ramChanged))

        // GPU label / fill change -> not visually equal; nil vs empty GpuReading -> visually equal.
        var gpuChanged = base
        gpuChanged.gpu = GpuReading(use: 35)
        #expect(!base.visuallyEqual(to: gpuChanged))

        let emptyGpuA = MeterState(cpu: 0.1, ram: 0.2, gpu: nil, rows: [])
        let emptyGpuB = MeterState(cpu: 0.1, ram: 0.2, gpu: GpuReading(use: nil, temp: nil), rows: [])
        #expect(emptyGpuA.visuallyEqual(to: emptyGpuB))

        // Rows or captions change -> not visually equal.
        var rowsChanged = base
        rowsChanged.rows = [rowB]
        #expect(!base.visuallyEqual(to: rowsChanged))

        var rowsNil = base
        rowsNil.rows = nil
        #expect(!base.visuallyEqual(to: rowsNil))

        var captionsChanged = base
        captionsChanged.captions = ["CPU", "32GB", "GPU"]
        #expect(!base.visuallyEqual(to: captionsChanged))
    }
}
