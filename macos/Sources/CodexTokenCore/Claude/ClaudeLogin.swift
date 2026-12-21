import Foundation

/// The Claude sign-in the week's login line ("… · 눌러서 다시 로그인") opens (Windows ClaudeTokenRenewal.OpenLoginWindow,
/// LoginArguments; OverlayContext.HandleLoginClicked). Windows starts `cmd.exe` in the overlay's own empty `renew` folder
/// running the bundled Claude Code's `auth login --claudeai`: it opens the browser, the user approves there, and Claude
/// Code stores the login itself. The window stays visible because the sign-in may ask for a code to be pasted.
/// On the Mac: a small `.command` script in that folder, opened in Terminal (`open -a Terminal <script>`), which then
/// runs it. Nothing here reads or sends a token.
public enum ClaudeLogin {
    /// OverlayContext.HandleLoginClicked: at most one sign-in window every 10 seconds.
    public static let every: TimeInterval = 10
    /// Windows NotifySaveFailure text when no Claude Code is found (the desktop app's bundled one, else a CLI install).
    public static let notFound = "Claude 앱에 포함된 Claude Code를 찾지 못했음. Claude 데스크톱 앱의 Code 탭을 한 번 연 뒤 다시 시도."
    public static let scriptName = "claude-login.command"
    /// What the window says before the sign-in starts (Windows' first echo; macOS Terminal may keep the window open
    /// after the script ends, depending on its profile, so it does not promise to close itself).
    public static let intro = "브라우저가 열리면 로그인하고 [승인]을 누르면 끝납니다. 끝나면 이 창은 닫아도 됩니다."

    /// ~/Library/Application Support/TokenOverlay/renew: an empty folder of the overlay's own, so no project files or
    /// project settings get involved (Windows: %APPDATA%\TokenOverlay\renew).
    public static var folder: URL { OverlayFolders.dataFolder.appendingPathComponent("renew", isDirectory: true) }

    /// The word as one shell word, in single quotes ('it'\''s').
    public static func quote(_ word: String) -> String { "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The script Terminal runs: into the empty folder, the intro, Claude Code's own browser sign-in, a 5-second pause
    /// (Windows `timeout /t 5`), then the shell ends.
    public static func script(cli: String, folder: URL) -> String {
        """
        #!/bin/zsh
        cd \(quote(folder.path)) || exit 1
        clear
        echo \(quote(intro))
        echo
        \(quote(cli)) auth login --claudeai
        sleep 5
        exit 0

        """
    }

    /// 설정 ▸ "Claude 로그인… (2분 갱신에 필요)" is offered only while no Claude Code login is stored (Windows
    /// `!ClaudeTokenRenewal.HasLogin`); on the Mac the last Claude usage reading tells it.
    public static func offered(lastProblem: String?) -> Bool { lastProblem == ClaudeUsage.noLogin }

    /// `open` with these arguments shows the script in a new Terminal window, which runs it.
    public static func openArguments(script: URL) -> [String] { ["-a", "Terminal", script.path] }

    /// Writes the script (owner-only, executable) into `folder` and hands it to `run` (the app: /usr/bin/open with
    /// `openArguments`). False when no Claude Code was found or the script could not be written or opened.
    public static func open(cli: String?, folder: URL = folder, run: (_ script: URL) throws -> Void) -> Bool {
        guard let cli else { return false }
        let manager = FileManager.default
        let file = folder.appendingPathComponent(scriptName)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(script(cli: cli, folder: folder).utf8).write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            try run(file)
            return true
        } catch {
            return false
        }
    }

    /// The 10-second guard: true when a sign-in window may open now (and from now the next waits 10 s), whether or not
    /// opening it then works, as on Windows.
    public struct Gate: Sendable {
        private var opened: Date?
        public init() {}
        public mutating func take(now: Date) -> Bool {
            if let opened, now.timeIntervalSince(opened) < ClaudeLogin.every, now >= opened { return false }
            opened = now
            return true
        }
    }
}
