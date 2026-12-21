import Foundation

// MARK: - Command Classifier

/// Deterministic classification result for one shell command.
public struct M6CommandClassification: Equatable, Sendable {
    public var isWindowsCommand: Bool = false
    public var m6CoordinatorUsed: Bool = false
    public var grepRegression: Bool = false
    public var findRegression: Bool = false
    public var parallelUsed: Bool = false
    public var fixedJ12Regression: Bool = false
    public var internalTmpLeak: Bool = false

    public var hasAnyRegression: Bool {
        !isWindowsCommand && (grepRegression || findRegression || fixedJ12Regression || internalTmpLeak)
    }

    public init(isWindowsCommand: Bool = false, m6CoordinatorUsed: Bool = false, grepRegression: Bool = false,
                findRegression: Bool = false, parallelUsed: Bool = false, fixedJ12Regression: Bool = false,
                internalTmpLeak: Bool = false) {
        self.isWindowsCommand = isWindowsCommand
        self.m6CoordinatorUsed = m6CoordinatorUsed
        self.grepRegression = grepRegression
        self.findRegression = findRegression
        self.parallelUsed = parallelUsed
        self.fixedJ12Regression = fixedJ12Regression
        self.internalTmpLeak = internalTmpLeak
    }
}

/// Shell-aware rule classifier for Paseo `tool_call` audit.
/// Operates on command positions (ignoring comments and quoted arguments) and never false-positives on URLs
/// (`https://`, `http://`, `file:///`, `s3://`) or external SSD paths (`/Volumes/...`).
public enum M6CommandClassifier {
    private static let wrapperKeywords: Set<String> = [
        "time", "env", "command", "builtin", "exec", "nohup", "nice", "sudo", "stdbuf",
        "if", "then", "elif", "else", "do", "while", "until", "!", "{", "export",
    ]

    private static let readOnlyCommands: Set<String> = [
        "ls", "stat", "cat", "head", "tail", "rg", "wc", "file", "readlink", "realpath",
        "du", "df", "test", "[", "[[", "echo", "printf", "git", "rm", "rmdir", "md5",
        "shasum", "sha256sum", "basename", "dirname", "pwd", "which", "type", "cd",
        "ps", "lsof", "open", "true", "false", "grep", "egrep", "fgrep", "find", "fd",
    ]

    private static let windowsExecutables: Set<String> = [
        "powershell", "powershell.exe", "pwsh.exe", "cmd.exe", "wmic", "wmic.exe",
        "robocopy", "robocopy.exe", "choco", "choco.exe", "winget", "winget.exe",
        "wsl.exe", "taskkill", "taskkill.exe", "schtasks", "schtasks.exe",
        "reg.exe", "icacls", "icacls.exe", "msbuild", "msbuild.exe", "nmake", "nmake.exe",
    ]

    private static let internalTempEnvKeys: Set<String> = [
        "TMPDIR", "TEMP", "TMP", "CARGO_TARGET_DIR", "SCCACHE_DIR",
        "UV_CACHE_DIR", "PIP_CACHE_DIR", "NPM_CONFIG_CACHE", "XDG_CACHE_HOME",
        "HF_HOME", "TORCH_HOME", "GOMODCACHE", "GOCACHE",
    ]

    private static let internalLeakPrefixes: [String] = [
        "/tmp", "/private/tmp", "/var/folders", "~/.cache", "$HOME/.cache",
        "${HOME}/.cache", "/Users/igayowai/.cache",
    ]

    private static let parallelFlagCommands: Set<String> = [
        "parallel", "xargs", "cargo", "make", "ninja", "cmake", "ctest",
        "rg", "fd", "swift", "pytest", "xcodebuild", "bazel", "buck2",
        "zstd", "pigz", "xz", "lbzip2", "tar", "rsync",
    ]

    private static let quoteSafeArgCommands: Set<String> = [
        "echo", "printf", "rg", "git", "grep", "egrep", "fgrep", "sed", "awk", "jq",
    ]

    private struct Token {
        var text: String
        var wasQuoted: Bool
        var startsWithQuote: Bool
        var isOperator: Bool
    }

    public static func classify(_ command: String) -> M6CommandClassification {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return M6CommandClassification() }

        if isWindowsCommand(trimmed) {
            return M6CommandClassification(isWindowsCommand: true)
        }

        var result = M6CommandClassification()
        let tokens = tokenize(trimmed)
        let segments = splitSegments(tokens)

        for segment in segments {
            classifySegment(segment.tokens, wrappedByM6Run: false, isPiped: segment.isPiped, into: &result)
        }
        return result
    }

    /// Detects Windows commands without false-positiving on URLs (`https://`, `http://`, `file:///`, `s3://`, etc.).
    public static func isWindowsCommand(_ command: String) -> Bool {
        // Check Windows drive-letter paths: isolated single ASCII letter followed by `:\` or `:/`
        // (preceded by start, whitespace, quote, `=`, `;`, `,`, `(`, or `[` — NEVER another alphanumeric char).
        let chars = Array(command)
        for i in 0..<chars.count {
            if chars[i] == ":", i >= 1, i + 1 < chars.count {
                let prev = chars[i - 1]
                let next = chars[i + 1]
                guard (next == "\\" || next == "/"),
                      (prev >= "A" && prev <= "Z") || (prev >= "a" && prev <= "z") else { continue }
                let beforeDrive: Character? = i >= 2 ? chars[i - 2] : nil
                let isBoundary: Bool
                if let b = beforeDrive {
                    isBoundary = !(b.isLetter || b.isNumber || b == "_" || b == "-" || b == ".")
                } else {
                    isBoundary = true
                }
                if isBoundary {
                    // Reject `file:///`, `http://`, `https://`, `s3://` (already excluded by boundary since 2+ letters)
                    // Also reject single-letter URL schemes like `a://` (double slash after colon)
                    if next == "/" && i + 2 < chars.count && chars[i + 2] == "/" {
                        continue
                    }
                    return true
                }
            }
        }

        // Check command-position Windows shells/tools
        let tokens = tokenize(command)
        for seg in splitSegments(tokens) {
            let segment = seg.tokens
            var idx = 0
            while idx < segment.count {
                let tok = segment[idx]
                if !tok.startsWithQuote && isEnvAssignment(tok.text) { idx += 1; continue }
                let base = baseCommandName(tok.text).lowercased()
                if windowsExecutables.contains(base) { return true }
                if base == "cmd", idx + 1 < segment.count {
                    let arg = segment[idx + 1].text.lowercased()
                    if arg == "/c" || arg == "/k" { return true }
                }
                break
            }
        }
        return false
    }

    // MARK: - Segment Analysis

    private static func classifySegment(_ segment: [Token], wrappedByM6Run: Bool, isPiped: Bool,
                                        into result: inout M6CommandClassification) {
        guard !segment.isEmpty else { return }

        var idx = 0
        var segmentCmd: String?
        var segmentArgs: [Token] = []
        var segmentHasCoordinator = wrappedByM6Run

        // Walk leading wrappers & env assignments, also checking env values for internal tmp leaks
        while idx < segment.count {
            let tok = segment[idx]
            if !tok.wasQuoted && isRedirectionOperator(tok.text) {
                if let target = redirectionTarget(tokens: segment, at: idx) {
                    if isInternalLeakPath(target) { result.internalTmpLeak = true }
                }
                idx += redirectionConsumedCount(tokens: segment, at: idx)
                continue
            }
            // M09: support quoted env values like `CARGO_TARGET_DIR="/tmp/x"` (startsWithQuote == false)
            if !tok.startsWithQuote, let (k, v) = splitEnvAssignment(tok.text) {
                if internalTempEnvKeys.contains(k), isInternalLeakPath(v) {
                    result.internalTmpLeak = true
                }
                if v.contains("{M6_WORKERS}") || v.contains("$(m6-workers") || v.contains("`m6-workers") {
                    segmentHasCoordinator = true
                    result.m6CoordinatorUsed = true
                }
                idx += 1
                continue
            }
            let base = baseCommandName(tok.text)
            let lower = base.lowercased()
            if lower == "export" {
                idx += 1
                // Inspect exported assignments in this segment
                while idx < segment.count {
                    let arg = segment[idx]
                    if !arg.startsWithQuote, let (k, v) = splitEnvAssignment(arg.text),
                       internalTempEnvKeys.contains(k), isInternalLeakPath(v) {
                        result.internalTmpLeak = true
                    }
                    idx += 1
                }
                return
            }
            if wrapperKeywords.contains(lower) {
                idx += 1
                if lower == "env" {
                    // Skip env flags like `-u VAR`
                    while idx < segment.count && segment[idx].text.hasPrefix("-") {
                        let f = segment[idx].text
                        idx += (f == "-u" || f == "-C") ? 2 : 1
                    }
                } else if lower == "nice" {
                    while idx < segment.count && segment[idx].text.hasPrefix("-") {
                        let f = segment[idx].text
                        idx += (f == "-n") ? 2 : 1
                    }
                } else if lower == "timeout" {
                    // timeout [opts] duration cmd...
                    while idx < segment.count && segment[idx].text.hasPrefix("-") { idx += 1 }
                    if idx < segment.count { idx += 1 } // duration
                }
                continue
            }
            segmentCmd = lower
            idx += 1
            break
        }

        guard let cmd = segmentCmd else { return }

        // If command is `m6-run`, record coordinator usage and advance ONLY the wrapped subcommand after `--`
        if cmd == "m6-run" || cmd == "m6-workers" {
            result.m6CoordinatorUsed = true
            result.parallelUsed = true
            segmentHasCoordinator = true
            if cmd == "m6-run", let dashDash = segment[idx...].firstIndex(where: { !$0.wasQuoted && $0.text == "--" }),
               dashDash + 1 < segment.count {
                let sub = Array(segment[(dashDash + 1)...])
                classifySegment(sub, wrappedByM6Run: true, isPiped: isPiped, into: &result)
                return
            }
        }

        // Collect remaining args & check inline redirections
        var argIdx = idx
        while argIdx < segment.count {
            let tok = segment[argIdx]
            if !tok.wasQuoted && isRedirectionOperator(tok.text) {
                if let target = redirectionTarget(tokens: segment, at: argIdx) {
                    if isInternalLeakPath(target) { result.internalTmpLeak = true }
                }
                argIdx += redirectionConsumedCount(tokens: segment, at: argIdx)
                continue
            }
            if !tok.startsWithQuote && (tok.text.contains("$(m6-workers") || tok.text.contains("`m6-workers")) {
                segmentHasCoordinator = true
                result.m6CoordinatorUsed = true
            } else if !quoteSafeArgCommands.contains(cmd) && tok.text.contains("{M6_WORKERS}") {
                segmentHasCoordinator = true
            }
            segmentArgs.append(tok)
            argIdx += 1
        }

        // 1. grep / find regressions (at command position only; allow non-recursive piped stdin `| grep`)
        if cmd == "grep" || cmd == "egrep" || cmd == "fgrep" {
            if !(isPiped && isPipedStdinGrep(args: segmentArgs)) {
                result.grepRegression = true
            }
        }
        if cmd == "find" {
            result.findRegression = true
        }

        // 2. Parallel usage & fixed -j 12+ regression (strictly scoped to current segment!)
        if cmd == "parallel" {
            result.parallelUsed = true
        }

        let coordinatorActive = segmentHasCoordinator
        if !quoteSafeArgCommands.contains(cmd) || parallelFlagCommands.contains(cmd) {
            var a = 0
            while a < segmentArgs.count {
                let tok = segmentArgs[a]
                // Skip quoted text arguments on search/echo/git commands
                if tok.wasQuoted && quoteSafeArgCommands.contains(cmd) { a += 1; continue }

                if let jobs = extractJobsNumber(args: segmentArgs, at: a, cmd: cmd) {
                    if jobs.value >= 2 && jobs.value <= 99 {
                        result.parallelUsed = true
                    }
                    if jobs.value >= 12 && !coordinatorActive && !jobs.usesCoordinatorVar {
                        result.fixedJ12Regression = true
                    }
                    a += jobs.consumed
                    continue
                }
                a += 1
            }
        }

        // 3. Internal temp/cache leak in write/output/target arguments (skip read-only commands)
        if !readOnlyCommands.contains(cmd) {
            if cmd == "cargo" || cmd == "swift" || cmd == "clang" || cmd == "gcc" || cmd == "rustc" {
                checkBuildOutputLeak(args: segmentArgs, into: &result)
            } else {
                checkGenericWriteLeak(cmd: cmd, args: segmentArgs, into: &result)
            }
        }
    }

    /// Returns true when a piped `grep`/`egrep`/`fgrep` invocation is strictly a non-recursive
    /// stdin pipeline filter (no `-r`/`-R`/`--recursive`/`-d recurse` and no file operands).
    private static func isPipedStdinGrep(args: [Token]) -> Bool {
        let longOptsWithArg: Set<String> = [
            "--regexp", "--file", "--max-count", "--after-context", "--before-context",
            "--context", "--directories", "--devices", "--binary-files", "--label",
            "--include", "--exclude", "--exclude-dir", "--exclude-from",
        ]
        var hasExplicitPattern = false
        var positionalCount = 0
        var fileOperandCount = 0
        var afterDoubleDash = false
        var i = 0
        while i < args.count {
            let tok = args[i]
            let arg = tok.text
            if !tok.wasQuoted && isFdDuplication(arg) {
                i += 1
                continue
            }
            if !afterDoubleDash && arg == "--" {
                afterDoubleDash = true
                i += 1
                continue
            }
            if !afterDoubleDash && arg.hasPrefix("--") && arg.count > 2 {
                if arg == "--recursive" || arg == "--directories=recurse" {
                    return false
                }
                if let eq = arg.firstIndex(of: "=") {
                    let opt = String(arg[..<eq])
                    if opt == "--regexp" || opt == "--file" {
                        hasExplicitPattern = true
                    }
                    i += 1
                    continue
                }
                if arg == "--regexp" || arg == "--file" {
                    hasExplicitPattern = true
                    i += 2
                    continue
                }
                if arg == "--directories" {
                    if i + 1 < args.count && args[i + 1].text == "recurse" {
                        return false
                    }
                    i += 2
                    continue
                }
                if longOptsWithArg.contains(arg) {
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            if !afterDoubleDash && arg.hasPrefix("-") && arg.count > 1 {
                let chars = Array(arg.dropFirst())
                var consumedNext = false
                for (ci, ch) in chars.enumerated() {
                    if ch == "r" || ch == "R" {
                        return false
                    }
                    if ch == "e" || ch == "f" {
                        hasExplicitPattern = true
                        if ci + 1 == chars.count {
                            consumedNext = true
                        }
                        break
                    }
                    if ch == "m" || ch == "A" || ch == "B" || ch == "C" || ch == "d" || ch == "D" {
                        if ci + 1 < chars.count {
                            if ch == "d" && String(chars[(ci + 1)...]) == "recurse" {
                                return false
                            }
                        } else {
                            if ch == "d" && i + 1 < args.count && args[i + 1].text == "recurse" {
                                return false
                            }
                            consumedNext = true
                        }
                        break
                    }
                }
                i += consumedNext ? 2 : 1
                continue
            }
            positionalCount += 1
            let isPatternSlot = !hasExplicitPattern && positionalCount == 1
            if !isPatternSlot && arg != "-" {
                fileOperandCount += 1
            }
            i += 1
        }
        return fileOperandCount == 0
    }

    private static func isFdDuplication(_ text: String) -> Bool {
        if text.hasPrefix(">&") { return true }
        if text.hasPrefix("1>&") || text.hasPrefix("2>&") || text.hasPrefix("&>&") { return true }
        return false
    }

    private struct JobsMatch {
        var value: Int
        var consumed: Int
        var usesCoordinatorVar: Bool
    }

    private static func extractJobsNumber(args: [Token], at index: Int, cmd: String) -> JobsMatch? {
        let t = args[index].text
        // Stop checking flags after `--` (except for parallel/xargs where flags precede command)
        if t == "--" { return nil }

        // Check `-j 12`, `-j12`, `--jobs 12`, `--jobs=12`
        if t == "-j" || t == "--jobs" || (cmd == "xargs" && t == "-P") || (cmd == "parallel" && t == "-P") {
            guard index + 1 < args.count else { return nil }
            let next = args[index + 1].text
            if next.contains("M6_WORKERS") || next.contains("m6-workers") {
                return JobsMatch(value: 0, consumed: 2, usesCoordinatorVar: true)
            }
            if let n = Int(next) {
                return JobsMatch(value: n, consumed: 2, usesCoordinatorVar: false)
            }
            return nil
        }

        if t.hasPrefix("-j"), t.count > 2 {
            let suffix = String(t.dropFirst(2))
            if suffix.contains("M6_WORKERS") { return JobsMatch(value: 0, consumed: 1, usesCoordinatorVar: true) }
            if let n = Int(suffix) { return JobsMatch(value: n, consumed: 1, usesCoordinatorVar: false) }
        }
        if t.hasPrefix("--jobs=") {
            let suffix = String(t.dropFirst(7))
            if suffix.contains("M6_WORKERS") { return JobsMatch(value: 0, consumed: 1, usesCoordinatorVar: true) }
            if let n = Int(suffix) { return JobsMatch(value: n, consumed: 1, usesCoordinatorVar: false) }
        }
        if (cmd == "xargs" || cmd == "parallel") && t.hasPrefix("-P"), t.count > 2 {
            let suffix = String(t.dropFirst(2))
            if suffix.contains("M6_WORKERS") { return JobsMatch(value: 0, consumed: 1, usesCoordinatorVar: true) }
            if let n = Int(suffix) { return JobsMatch(value: n, consumed: 1, usesCoordinatorVar: false) }
        }
        return nil
    }

    private static func checkBuildOutputLeak(args: [Token], into result: inout M6CommandClassification) {
        for i in 0..<args.count {
            let t = args[i].text
            for flag in ["--target-dir=", "--scratch-path=", "--cache-path=", "--build-path=", "-o="] {
                if t.hasPrefix(flag), isInternalLeakPath(String(t.dropFirst(flag.count))) {
                    result.internalTmpLeak = true
                    return
                }
            }
            if ["--target-dir", "--scratch-path", "--cache-path", "--build-path", "-o"].contains(t), i + 1 < args.count {
                if isInternalLeakPath(args[i + 1].text) {
                    result.internalTmpLeak = true
                    return
                }
            }
        }
    }

    private static func checkGenericWriteLeak(cmd: String, args: [Token], into result: inout M6CommandClassification) {
        // Explicit write-destination flags across common CLI tools
        let destFlags: Set<String> = ["-o", "--output", "-O", "-C", "-d", "--directory", "-p", "--tmpdir", "--cache-dir", "--target", "--out", "--dest"]
        for i in 0..<args.count {
            let t = args[i].text
            if let eq = t.firstIndex(of: "="), t.hasPrefix("-") {
                let key = String(t[..<eq])
                let val = String(t[t.index(after: eq)...])
                if (key == "of" || destFlags.contains(key) || key.contains("cache") || key.contains("tmp") || key.contains("out") || key.contains("dir")),
                   isInternalLeakPath(val) {
                    result.internalTmpLeak = true
                    return
                }
            }
            if cmd == "dd" && t.hasPrefix("of=") && isInternalLeakPath(String(t.dropFirst(3))) {
                result.internalTmpLeak = true
                return
            }
            if destFlags.contains(t), i + 1 < args.count, isInternalLeakPath(args[i + 1].text) {
                result.internalTmpLeak = true
                return
            }
        }

        // Positional destination checks for writing commands
        let positionalWriters: Set<String> = [
            "mktemp", "mkdir", "touch", "tee", "cp", "mv", "ditto", "rsync", "tar", "unzip", "zip",
            "sqlite3", "duckdb", "python", "python3", "node", "bun", "ffmpeg", "zstd", "gzip", "pigz",
        ]
        guard positionalWriters.contains(cmd) else { return }

        let positional = args.filter { !$0.text.hasPrefix("-") }
        if cmd == "cp" || cmd == "mv" || cmd == "ditto" || cmd == "rsync" {
            // Only the destination (last positional arg) writes; reading FROM /tmp into /Volumes is NOT a leak!
            if let dest = positional.last, isInternalLeakPath(dest.text) {
                result.internalTmpLeak = true
            }
            return
        }
        if cmd == "python" || cmd == "python3" || cmd == "node" || cmd == "bun" {
            // Check inline scripts (`-c` / `-e`) or script path written/executed in /tmp
            for arg in args {
                if arg.text.contains("/tmp/") || arg.text.contains("/private/tmp/") || arg.text.contains("/var/folders/") || arg.text.contains("~/.cache") {
                    if containsInternalLeakInInlineCode(arg.text) {
                        result.internalTmpLeak = true
                        return
                    }
                }
            }
            return
        }
        for p in positional {
            if isInternalLeakPath(p.text) {
                result.internalTmpLeak = true
                return
            }
        }
    }

    private static func containsInternalLeakInInlineCode(_ text: String) -> Bool {
        // Strip external volume paths first so `/Volumes/P5 PLUS 2TB/ai-data/tmp` never matches
        let sanitized = stripExternalVolumePaths(text)
        for prefix in ["/tmp/", "/private/tmp/", "/var/folders/", "~/.cache", "/Users/igayowai/.cache"] {
            if sanitized.contains(prefix) { return true }
        }
        return false
    }

    public static func isInternalLeakPath(_ raw: String) -> Bool {
        let cleaned = stripExternalVolumePaths(raw).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !cleaned.isEmpty, !cleaned.hasPrefix("/Volumes/") else { return false }
        for prefix in internalLeakPrefixes {
            if cleaned == prefix || cleaned.hasPrefix(prefix + "/") {
                return true
            }
        }
        return false
    }

    private static let externalVolumeRegexes: [NSRegularExpression] = [
        // Quoted paths with spaces inside inline scripts (stops at matching quote)
        try! NSRegularExpression(pattern: #"(?<=["'])/Volumes/[^"'\n]+"#),
        // Known M6 external SSD path containing spaces
        try! NSRegularExpression(pattern: #"/Volumes/P5 PLUS 2TB(?:/[^\s"'`;|&>)]*)?"#),
        // General unquoted external volume path
        try! NSRegularExpression(pattern: #"/Volumes/[^\s"'`;|&>)]+"#),
    ]

    private static func stripExternalVolumePaths(_ text: String) -> String {
        guard text.contains("/Volumes/") else { return text }
        var out = text
        for regex in externalVolumeRegexes {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "")
        }
        return out
    }

    // MARK: - Lightweight Shell Tokenizer

    private static func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0
        var current = ""
        var hadQuote = false
        var startedWithQuote = false
        var hasToken = false
        var pendingHeredocs: [(delimiter: String, stripTabs: Bool)] = []

        func flush() {
            if hasToken {
                tokens.append(Token(text: current, wasQuoted: hadQuote, startsWithQuote: startedWithQuote, isOperator: false))
                current = ""
                hadQuote = false
                startedWithQuote = false
                hasToken = false
            }
        }

        while i < chars.count {
            let c = chars[i]

            // Whitespace
            if c == " " || c == "\t" || c == "\r" {
                flush()
                i += 1
                continue
            }

            // Newline acts as command separator; also consumes any pending heredoc bodies (M09)
            if c == "\n" {
                flush()
                tokens.append(Token(text: "\n", wasQuoted: false, startsWithQuote: false, isOperator: true))
                i += 1
                while !pendingHeredocs.isEmpty && i < chars.count {
                    let hd = pendingHeredocs.removeFirst()
                    while i < chars.count {
                        var lineStart = i
                        while i < chars.count && chars[i] != "\n" { i += 1 }
                        var lineEnd = i
                        if i < chars.count && chars[i] == "\n" { i += 1 }
                        if lineEnd > lineStart && chars[lineEnd - 1] == "\r" { lineEnd -= 1 }
                        if hd.stripTabs {
                            while lineStart < lineEnd && chars[lineStart] == "\t" { lineStart += 1 }
                        }
                        let line = String(chars[lineStart..<lineEnd])
                        if line == hd.delimiter { break }
                    }
                }
                continue
            }

            // Unquoted comment `#...` at token start
            if c == "#" && !hasToken {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }

            // Heredoc operator `<<` / `<<-` (not here-string `<<<`)
            if c == "<" && i + 1 < chars.count && chars[i + 1] == "<" {
                if i + 2 < chars.count && chars[i + 2] == "<" {
                    // Here-string `<<<`: consume operator without treating next lines as heredoc
                    flush()
                    i += 3
                    continue
                }
                flush()
                i += 2
                var stripTabs = false
                if i < chars.count && chars[i] == "-" {
                    stripTabs = true
                    i += 1
                }
                while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
                var delim = ""
                while i < chars.count {
                    let dc = chars[i]
                    if dc == " " || dc == "\t" || dc == "\r" || dc == "\n"
                        || dc == ";" || dc == "|" || dc == "&" || dc == ">" || dc == "<" || dc == "(" || dc == ")" {
                        break
                    }
                    if dc == "'" || dc == "\"" {
                        let q = dc
                        i += 1
                        while i < chars.count && chars[i] != q && chars[i] != "\n" {
                            delim.append(chars[i])
                            i += 1
                        }
                        if i < chars.count && chars[i] == q { i += 1 }
                    } else if dc == "\\" && i + 1 < chars.count {
                        delim.append(chars[i + 1])
                        i += 2
                    } else {
                        delim.append(dc)
                        i += 1
                    }
                }
                if !delim.isEmpty {
                    pendingHeredocs.append((delim, stripTabs))
                }
                continue
            }

            // Command substitution `$(...)` kept inside current token so `$(m6-workers search)` stays intact
            if c == "$" && i + 1 < chars.count && chars[i + 1] == "(" {
                hasToken = true
                current.append("$(")
                i += 2
                var depth = 1
                while i < chars.count && depth > 0 {
                    let sc = chars[i]
                    if sc == "'" {
                        current.append(sc); i += 1
                        while i < chars.count && chars[i] != "'" { current.append(chars[i]); i += 1 }
                        if i < chars.count { current.append(chars[i]); i += 1 }
                    } else if sc == "\"" {
                        current.append(sc); i += 1
                        while i < chars.count && chars[i] != "\"" {
                            if chars[i] == "\\" && i + 1 < chars.count {
                                current.append(chars[i]); current.append(chars[i + 1]); i += 2
                            } else {
                                current.append(chars[i]); i += 1
                            }
                        }
                        if i < chars.count { current.append(chars[i]); i += 1 }
                    } else if sc == "(" {
                        depth += 1; current.append(sc); i += 1
                    } else if sc == ")" {
                        depth -= 1; current.append(sc); i += 1
                    } else {
                        current.append(sc); i += 1
                    }
                }
                continue
            }

            // Backtick substitution `` `...` `` kept inside current token
            if c == "`" {
                hasToken = true
                current.append(c)
                i += 1
                while i < chars.count && chars[i] != "`" {
                    current.append(chars[i])
                    i += 1
                }
                if i < chars.count { current.append(chars[i]); i += 1 }
                continue
            }

            // Single-quoted string
            if c == "'" {
                if !hasToken { startedWithQuote = true }
                hasToken = true
                hadQuote = true
                i += 1
                while i < chars.count && chars[i] != "'" {
                    current.append(chars[i])
                    i += 1
                }
                if i < chars.count { i += 1 }
                continue
            }

            // Double-quoted string
            if c == "\"" {
                if !hasToken { startedWithQuote = true }
                hasToken = true
                hadQuote = true
                i += 1
                while i < chars.count && chars[i] != "\"" {
                    if chars[i] == "\\" && i + 1 < chars.count {
                        let next = chars[i + 1]
                        if next == "\"" || next == "\\" || next == "$" || next == "`" {
                            current.append(next)
                            i += 2
                            continue
                        }
                    }
                    current.append(chars[i])
                    i += 1
                }
                if i < chars.count { i += 1 }
                continue
            }

            // Backslash escape outside quotes
            if c == "\\" && i + 1 < chars.count {
                hasToken = true
                current.append(chars[i + 1])
                i += 2
                continue
            }

            // Two-char command separators: &&, ||, |&
            if ((c == "&" || c == "|") && i + 1 < chars.count && chars[i + 1] == c)
                || (c == "|" && i + 1 < chars.count && chars[i + 1] == "&") {
                flush()
                tokens.append(Token(text: String([c, chars[i + 1]]), wasQuoted: false, startsWithQuote: false, isOperator: true))
                i += 2
                continue
            }

            // Single-char command separators: ;, |, (, )
            if c == ";" || c == "|" || c == "(" || c == ")" {
                flush()
                tokens.append(Token(text: String(c), wasQuoted: false, startsWithQuote: false, isOperator: true))
                i += 1
                continue
            }

            // Redirections: &>, >>, >, 1>, 2>, etc.
            if c == ">" {
                if !hasToken {
                    if i + 1 < chars.count && chars[i + 1] == ">" {
                        tokens.append(Token(text: ">>", wasQuoted: false, startsWithQuote: false, isOperator: false))
                        i += 2
                    } else if i + 1 < chars.count && chars[i + 1] == "&" {
                        // e.g. >&2
                        var op = ">&"
                        i += 2
                        while i < chars.count && chars[i].isNumber { op.append(chars[i]); i += 1 }
                        tokens.append(Token(text: op, wasQuoted: false, startsWithQuote: false, isOperator: false))
                    } else {
                        tokens.append(Token(text: ">", wasQuoted: false, startsWithQuote: false, isOperator: false))
                        i += 1
                    }
                    continue
                } else if current == "1" || current == "2" || current == "&" {
                    current.append(">")
                    i += 1
                    if i < chars.count && chars[i] == ">" {
                        current.append(chars[i])
                        i += 1
                    } else if i < chars.count && chars[i] == "&" {
                        current.append(chars[i])
                        i += 1
                        if i < chars.count && chars[i] == "-" {
                            current.append("-")
                            i += 1
                        } else {
                            while i < chars.count && chars[i].isNumber {
                                current.append(chars[i])
                                i += 1
                            }
                        }
                    }
                    flush()
                    continue
                } else {
                    flush()
                    continue
                }
            }

            // Background `&` (not `&>` which is handled above)
            if c == "&" {
                if i + 1 < chars.count && chars[i + 1] == ">" {
                    flush()
                    current = "&"
                    hasToken = true
                    i += 1
                    continue
                }
                flush()
                tokens.append(Token(text: "&", wasQuoted: false, startsWithQuote: false, isOperator: true))
                i += 1
                continue
            }

            hasToken = true
            current.append(c)
            i += 1
        }
        flush()
        return tokens
    }

    private struct Segment {
        var tokens: [Token]
        var isPiped: Bool
    }

    private static func splitSegments(_ tokens: [Token]) -> [Segment] {
        var segments: [Segment] = []
        var cur: [Token] = []
        var nextIsPiped = false
        for tok in tokens {
            if tok.isOperator {
                let hadTokens = !cur.isEmpty
                if hadTokens {
                    segments.append(Segment(tokens: cur, isPiped: nextIsPiped))
                    cur.removeAll(keepingCapacity: true)
                }
                if tok.text == "|" || tok.text == "|&" {
                    nextIsPiped = true
                } else if tok.text == "\n" && !hadTokens && nextIsPiped {
                    // Multiline pipe continuation (`cmd |\n  grep pat`) keeps pipe state
                    nextIsPiped = true
                } else {
                    nextIsPiped = false
                }
            } else {
                cur.append(tok)
            }
        }
        if !cur.isEmpty { segments.append(Segment(tokens: cur, isPiped: nextIsPiped)) }
        return segments
    }

    private static func baseCommandName(_ token: String) -> String {
        if let slash = token.lastIndex(of: "/") {
            return String(token[token.index(after: slash)...])
        }
        return token
    }

    private static func isEnvAssignment(_ text: String) -> Bool {
        splitEnvAssignment(text) != nil
    }

    private static func splitEnvAssignment(_ text: String) -> (String, String)? {
        guard let eq = text.firstIndex(of: "="), eq > text.startIndex else { return nil }
        let name = String(text[..<eq])
        guard let first = name.first, first.isLetter || first == "_" else { return nil }
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        let value = String(text[text.index(after: eq)...])
        return (name, value)
    }

    private static func isRedirectionOperator(_ text: String) -> Bool {
        if text == ">" || text == ">>" || text == "1>" || text == "1>>" || text == "2>" || text == "2>>"
            || text == "&>" || text == "&>>" {
            return true
        }
        if text.hasPrefix(">") && text.count > 1 && !text.hasPrefix(">&") { return true }
        if text.hasPrefix("1>") || text.hasPrefix("2>") || text.hasPrefix("&>") {
            return !text.contains(">&")
        }
        return false
    }

    private static func redirectionTarget(tokens: [Token], at idx: Int) -> String? {
        let t = tokens[idx].text
        if ["1>", "1>>", "2>", "2>>", "&>", "&>>", ">", ">>"].contains(t) {
            return idx + 1 < tokens.count ? tokens[idx + 1].text : nil
        }
        // Inline attached target like `>/tmp/out` or `2>/tmp/err`
        if let gt = t.lastIndex(of: ">") {
            let tail = String(t[t.index(after: gt)...])
            return tail.isEmpty ? nil : tail
        }
        return nil
    }

    private static func redirectionConsumedCount(tokens: [Token], at idx: Int) -> Int {
        let t = tokens[idx].text
        if ["1>", "1>>", "2>", "2>>", "&>", "&>>", ">", ">>"].contains(t) {
            return idx + 1 < tokens.count ? 2 : 1
        }
        return 1
    }
}

// MARK: - M6PaseoAudit

/// Incremental read-only `paseo.db` scanner maintaining a 1-hour sliding window of rule audit summaries.
/// Opens, executes short queries, and closes immediately (WAL read transaction < 2 ms, zero checkpoint interference).
/// NEVER retains raw command strings, file paths, or secrets in memory.
public final class M6PaseoAudit {
    private struct ScopeWatermark: Equatable {
        var epoch: String
        var nextSeq: Int64
        var activeMaxSeqEnd: Int64
        var retirementCount: Int64
        var maxSeenSeqStart: Int64 = 0
        var maxSeenSeqEnd: Int64 = 0
        var minRecentSeqStart: Int64 = 0
    }

    private struct RowKey: Hashable {
        var scopeId: Int64
        var seqStart: Int64
    }

    private struct EventSummary {
        var timestamp: Date
        var isShell: Bool
        var isRunning: Bool
        var m6Coordinator: Bool
        var grepRegression: Bool
        var findRegression: Bool
        var fixedJ12Regression: Bool
        var internalTmpLeak: Bool
        var readPathHash: Int?
        var isLargeOutput: Bool
    }

    private struct ProjectedRow {
        var seqStart: Int64
        var seqEnd: Int64
        var isValid: Bool
        var itemType: String?
        var timestamp: String?
        var status: String?
        var name: String?
        var detailType: String?
        var filePath: String?
        var path: String?
        var command: String?
        var cmd: String?
        var inputCommand: String?
        var inputCommandLine: String?
        var inputCmd: String?
        var outputBytes: Int64
    }

    /// SQLite-side JSON projection: extracts only the scalar fields and output byte length needed for audit,
    /// avoiding transferring multi-MB `detail.output` strings or running `JSONSerialization` in Swift.
    private static let projectedSelectSQL = """
        SELECT seq_start, seq_end,
               json_valid(row),
               CASE WHEN json_valid(row) = 1 THEN json_type(row, '$.item') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.timestamp') = 'text' THEN json_extract(row, '$.timestamp') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.status') = 'text' THEN json_extract(row, '$.item.status') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.name') = 'text' THEN json_extract(row, '$.item.name') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.type') = 'text' THEN json_extract(row, '$.item.detail.type') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.filePath') = 'text' THEN json_extract(row, '$.item.detail.filePath') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.path') = 'text' THEN json_extract(row, '$.item.detail.path') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.command') = 'text' THEN json_extract(row, '$.item.detail.command') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.cmd') = 'text' THEN json_extract(row, '$.item.detail.cmd') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.input.command') = 'text' THEN json_extract(row, '$.item.detail.input.command') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.input.CommandLine') = 'text' THEN json_extract(row, '$.item.detail.input.CommandLine') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.input.cmd') = 'text' THEN json_extract(row, '$.item.detail.input.cmd') ELSE NULL END,
               CASE WHEN json_valid(row) = 1 AND json_type(row, '$.item.detail.output') = 'text'
                    THEN length(CAST(json_extract(row, '$.item.detail.output') AS BLOB)) ELSE 0 END
        FROM timeline_rows
        """

    private static func readProjectedRow(_ row: AppSQLite.Row, fallbackSeqStart: Int64? = nil) -> ProjectedRow? {
        guard let seqStart = row.long(0) ?? fallbackSeqStart else { return nil }
        let seqEnd = row.long(1) ?? seqStart
        return ProjectedRow(
            seqStart: seqStart,
            seqEnd: seqEnd,
            isValid: (row.long(2) ?? 0) == 1,
            itemType: row.text(3),
            timestamp: row.text(4),
            status: row.text(5),
            name: row.text(6),
            detailType: row.text(7),
            filePath: row.text(8),
            path: row.text(9),
            command: row.text(10),
            cmd: row.text(11),
            inputCommand: row.text(12),
            inputCommandLine: row.text(13),
            inputCmd: row.text(14),
            outputBytes: row.long(15) ?? 0
        )
    }

    private enum ScopeFetchKind {
        case fullRescan
        case delta(prevMaxSeqStart: Int64, prevMaxSeqEnd: Int64)
        case runningRecheckOnly
    }

    private struct FetchedScope {
        var scopeId: Int64
        var kind: ScopeFetchKind
        var watermark: ScopeWatermark
        var indexMaxSeqStart: Int64
        var rows: [ProjectedRow]
        var recheckedRunning: [RowKey: ProjectedRow?]
    }

    public static let defaultWindowSeconds: TimeInterval = 3600
    public static let runningRowTTLSeconds: TimeInterval = 600
    public static let largeOutputThresholdBytes = 20_480

    private let databasePath: String
    private let windowSeconds: TimeInterval
    private var scopeWatermarks: [Int64: ScopeWatermark] = [:]
    private var events: [RowKey: EventSummary] = [:]
    private var runningRows: [RowKey: Date] = [:]
    private var initialized = false

    // B02 / B10: reusable ISO8601 formatters (never allocated per row)
    private let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public init(databasePath: String? = nil, windowSeconds: TimeInterval = M6PaseoAudit.defaultWindowSeconds) {
        self.databasePath = databasePath ?? AppPaths.join(PaseoAgentTitles.defaultHome, "paseo.db")
        self.windowSeconds = windowSeconds
    }

    public func reset() {
        scopeWatermarks.removeAll()
        events.removeAll()
        runningRows.removeAll()
        initialized = false
    }

    private func parseISO(_ text: String) -> Date? {
        isoWithFrac.date(from: text) ?? isoPlain.date(from: text)
    }

    /// Runs one incremental read-only scan and returns the 1-hour sliding window summary.
    /// B02: closes SQLite BEFORE JSON parsing & command classification so WAL read lock hold time stays < 2ms.
    /// B10: never early-exits on out-of-order timestamps.
    /// B11: stages all updates and commits atomically ONLY when every query succeeds and all rows parse cleanly.
    public func scan(now: Date = Date()) -> M6PaseoAuditSnapshot {
        let cutoff = now.addingTimeInterval(-windowSeconds)
        let runningCutoff = now.addingTimeInterval(-Self.runningRowTTLSeconds)
        // 15-hour safety margin for SQL pre-filter so all ISO8601 UTC±14h timezone offsets are included before exact Date check
        let sqlCutoffStr = isoWithFrac.string(from: cutoff.addingTimeInterval(-54000))

        // Phase 1: Short SQLite read-only transaction (collect raw rows only; zero JSON/regex work while DB is open)
        var currentScopes: [Int64: ScopeWatermark] = [:]
        var fetchedScopes: [FetchedScope] = []
        var queryFailed = false
        let dbStartNs = DispatchTime.now().uptimeNanoseconds

        let dbOpened: Bool = {
            guard FileManager.default.fileExists(atPath: databasePath),
                  let db = AppSQLite.openReadOnly(databasePath) else {
                return false
            }

            let scopesOk = db.query("SELECT id, epoch, next_seq, active_max_seq_end, retirement_count FROM timeline_scopes") { row in
                guard let id = row.long(0),
                      let epoch = row.text(1),
                      let nextSeq = row.long(2),
                      let activeMaxSeqEnd = row.long(3),
                      let retirementCount = row.long(4) else { return }
                currentScopes[id] = ScopeWatermark(
                    epoch: epoch,
                    nextSeq: nextSeq,
                    activeMaxSeqEnd: activeMaxSeqEnd,
                    retirementCount: retirementCount
                )
            }
            guard scopesOk else {
                queryFailed = true
                return true
            }

            let activeRunning = runningRows.filter { $0.value >= runningCutoff && currentScopes[$0.key.scopeId] != nil }

            for (scopeId, wm) in currentScopes {
                let previous = scopeWatermarks[scopeId]

                if !initialized || previous == nil {
                    guard wm.activeMaxSeqEnd > 0 else { continue }
                    guard let res = fetchScopeFull(db: db, scopeId: scopeId, wm: wm, sqlCutoffStr: sqlCutoffStr) else {
                        queryFailed = true
                        return true
                    }
                    fetchedScopes.append(res)
                    continue
                }

                let prev = previous!
                let epochOrRetireChanged = (prev.epoch != wm.epoch || prev.retirementCount != wm.retirementCount
                                            || wm.nextSeq < prev.nextSeq)
                let seqAdvanced = (prev.nextSeq != wm.nextSeq || prev.activeMaxSeqEnd != wm.activeMaxSeqEnd)
                let scopeRunningKeys = activeRunning.keys.filter { $0.scopeId == scopeId }

                if epochOrRetireChanged {
                    guard let res = fetchScopeFull(db: db, scopeId: scopeId, wm: wm, sqlCutoffStr: sqlCutoffStr) else {
                        queryFailed = true
                        return true
                    }
                    fetchedScopes.append(res)
                } else if seqAdvanced {
                    guard let res = fetchScopeDelta(
                        db: db,
                        scopeId: scopeId,
                        wm: wm,
                        prev: prev,
                        runningKeys: scopeRunningKeys
                    ) else {
                        queryFailed = true
                        return true
                    }
                    fetchedScopes.append(res)
                } else if !scopeRunningKeys.isEmpty {
                    guard let res = fetchScopeRunningOnly(db: db, scopeId: scopeId, prev: prev, runningKeys: scopeRunningKeys) else {
                        queryFailed = true
                        return true
                    }
                    fetchedScopes.append(res)
                }
            }
            return true
        }()

        let dbEndNs = DispatchTime.now().uptimeNanoseconds
        let dbReadMs = Double(dbEndNs > dbStartNs ? dbEndNs - dbStartNs : 0) / 1_000_000.0

        guard dbOpened, !queryFailed else {
            return M6PaseoAuditSnapshot(available: false, grade: .unobservable, windowSeconds: windowSeconds,
                                        dbReadDurationMs: dbReadMs, updatedAt: now)
        }

        // Phase 2: Parse JSON & classify commands strictly AFTER SQLite connection is closed (B02 + B11 staging)
        var nextWatermarks = scopeWatermarks
        var nextEvents = events
        var nextRunningRows = runningRows.filter { $0.value >= runningCutoff && currentScopes[$0.key.scopeId] != nil }

        // Prune scopes that no longer exist
        for oldScope in nextWatermarks.keys where currentScopes[oldScope] == nil {
            nextWatermarks.removeValue(forKey: oldScope)
            nextEvents = nextEvents.filter { $0.key.scopeId != oldScope }
            nextRunningRows = nextRunningRows.filter { $0.key.scopeId != oldScope }
        }
        // Record empty initial scopes without needing queries
        for (scopeId, wm) in currentScopes where (!initialized || nextWatermarks[scopeId] == nil) && wm.activeMaxSeqEnd <= 0 {
            nextWatermarks[scopeId] = wm
        }

        var sawCorruptRow = false
        for fetched in fetchedScopes {
            let scopeId = fetched.scopeId
            var updatedWm = fetched.watermark
            var maxStart: Int64
            var maxEnd: Int64

            switch fetched.kind {
            case .fullRescan:
                nextEvents = nextEvents.filter { $0.key.scopeId != scopeId }
                nextRunningRows = nextRunningRows.filter { $0.key.scopeId != scopeId }
                maxStart = fetched.indexMaxSeqStart
                maxEnd = fetched.watermark.activeMaxSeqEnd
            case .delta(let prevMaxStart, let prevMaxEnd):
                maxStart = prevMaxStart
                maxEnd = prevMaxEnd
            case .runningRecheckOnly:
                maxStart = updatedWm.maxSeenSeqStart
                maxEnd = updatedWm.maxSeenSeqEnd
            }

            for projected in fetched.rows {
                guard let parsed = parseProjectedRow(projected, fallbackNow: now) else {
                    sawCorruptRow = true
                    break
                }
                maxStart = max(maxStart, projected.seqStart)
                maxEnd = max(maxEnd, projected.seqEnd)
                let key = RowKey(scopeId: scopeId, seqStart: projected.seqStart)
                if parsed.timestamp < cutoff {
                    nextEvents.removeValue(forKey: key)
                    nextRunningRows.removeValue(forKey: key)
                    continue
                }
                nextEvents[key] = parsed
                if parsed.isRunning && parsed.timestamp >= runningCutoff {
                    nextRunningRows[key] = parsed.timestamp
                } else {
                    nextRunningRows.removeValue(forKey: key)
                }
            }
            if sawCorruptRow { break }

            for (key, maybeProjected) in fetched.recheckedRunning {
                guard let projected = maybeProjected else {
                    nextEvents.removeValue(forKey: key)
                    nextRunningRows.removeValue(forKey: key)
                    continue
                }
                guard let parsed = parseProjectedRow(projected, fallbackNow: now) else {
                    sawCorruptRow = true
                    break
                }
                maxEnd = max(maxEnd, projected.seqEnd)
                if parsed.timestamp < cutoff {
                    nextEvents.removeValue(forKey: key)
                    nextRunningRows.removeValue(forKey: key)
                    continue
                }
                nextEvents[key] = parsed
                if parsed.isRunning && parsed.timestamp >= runningCutoff {
                    nextRunningRows[key] = parsed.timestamp
                } else {
                    nextRunningRows.removeValue(forKey: key)
                }
            }
            if sawCorruptRow { break }

            updatedWm.maxSeenSeqStart = max(updatedWm.maxSeenSeqStart, maxStart)
            updatedWm.maxSeenSeqEnd = max(updatedWm.maxSeenSeqEnd, maxEnd)
            let scopeMinRecent = nextEvents.keys
                .filter { $0.scopeId == scopeId }
                .map(\.seqStart)
                .min()
            updatedWm.minRecentSeqStart = scopeMinRecent ?? updatedWm.maxSeenSeqStart
            nextWatermarks[scopeId] = updatedWm
        }

        // B11: if any row failed to parse, discard staging updates and do NOT advance watermarks
        if sawCorruptRow {
            return M6PaseoAuditSnapshot(available: false, grade: .unobservable, windowSeconds: windowSeconds,
                                        dbReadDurationMs: dbReadMs, updatedAt: now)
        }

        // Commit transactionally
        scopeWatermarks = nextWatermarks
        events = nextEvents.filter { $0.value.timestamp >= cutoff }
        runningRows = nextRunningRows
        initialized = true

        return summarize(scannedScopes: fetchedScopes.count, dbReadDurationMs: dbReadMs, now: now)
    }

    // MARK: - Projected SQLite Fetch Helpers (Zero raw-JSON / Foundation parsing)

    private func fetchScopeFull(db: AppSQLite, scopeId: Int64, wm: ScopeWatermark, sqlCutoffStr: String) -> FetchedScope? {
        var indexMaxStart: Int64 = 0
        let maxOk = db.query(
            "SELECT COALESCE(MAX(seq_start), 0) FROM timeline_rows "
                + "WHERE scope_id = ?1 AND item_type = 'tool_call' AND retired_by IS NULL",
            [.int(scopeId)]
        ) { row in
            indexMaxStart = row.long(0) ?? 0
        }
        guard maxOk else { return nil }

        var rows: [ProjectedRow] = []
        if indexMaxStart > 0 {
            let ok = db.query(
                Self.projectedSelectSQL
                    + " WHERE scope_id = ?1 AND item_type = 'tool_call' AND retired_by IS NULL "
                    + "AND (json_valid(row) = 0 OR json_extract(row, '$.timestamp') IS NULL OR json_extract(row, '$.timestamp') >= ?2)",
                [.int(scopeId), .text(sqlCutoffStr)]
            ) { row in
                guard let projected = Self.readProjectedRow(row) else { return }
                rows.append(projected)
            }
            guard ok else { return nil }
        }
        return FetchedScope(scopeId: scopeId, kind: .fullRescan, watermark: wm,
                            indexMaxSeqStart: indexMaxStart, rows: rows, recheckedRunning: [:])
    }

    private func fetchScopeDelta(db: AppSQLite, scopeId: Int64, wm: ScopeWatermark, prev: ScopeWatermark,
                                 runningKeys: [RowKey]) -> FetchedScope? {
        var rows: [ProjectedRow] = []
        var handledSeqStarts: Set<Int64> = []

        // 1. Newly inserted rows (B10: NO early-stop on old timestamp!)
        let q1Ok = db.query(
            Self.projectedSelectSQL
                + " WHERE scope_id = ?1 AND item_type = 'tool_call' AND retired_by IS NULL AND seq_start > ?2",
            [.int(scopeId), .int(prev.maxSeenSeqStart)]
        ) { row in
            guard let projected = Self.readProjectedRow(row) else { return }
            handledSeqStarts.insert(projected.seqStart)
            rows.append(projected)
        }
        guard q1Ok else { return nil }

        // 2. Older recent rows with bumped seq_end (bounded by covering index range so we never full-scan ancient history)
        if wm.activeMaxSeqEnd > prev.activeMaxSeqEnd {
            let anchor = prev.minRecentSeqStart > 0 ? prev.minRecentSeqStart : prev.maxSeenSeqStart
            let lowerBound = max(0, min(anchor, prev.maxSeenSeqStart - 64))
            let q2Ok = db.query(
                Self.projectedSelectSQL
                    + " WHERE scope_id = ?1 AND item_type = 'tool_call' AND retired_by IS NULL "
                    + "AND seq_start >= ?4 AND seq_start <= ?2 AND seq_end > ?3",
                [.int(scopeId), .int(prev.maxSeenSeqStart), .int(prev.maxSeenSeqEnd), .int(lowerBound)]
            ) { row in
                guard let projected = Self.readProjectedRow(row) else { return }
                handledSeqStarts.insert(projected.seqStart)
                rows.append(projected)
            }
            guard q2Ok else { return nil }
        }

        // 3. Remaining bounded-TTL running rows not already fetched above
        var rechecked: [RowKey: ProjectedRow?] = [:]
        for key in runningKeys where !handledSeqStarts.contains(key.seqStart) {
            var found: ProjectedRow?
            let q3Ok = db.query(
                Self.projectedSelectSQL
                    + " WHERE scope_id = ?1 AND seq_start = ?2 AND item_type = 'tool_call' AND retired_by IS NULL LIMIT 1",
                [.int(key.scopeId), .int(key.seqStart)]
            ) { row in
                found = Self.readProjectedRow(row, fallbackSeqStart: key.seqStart)
            }
            guard q3Ok else { return nil }
            rechecked[key] = found
        }

        return FetchedScope(scopeId: scopeId, kind: .delta(prevMaxSeqStart: prev.maxSeenSeqStart, prevMaxSeqEnd: prev.maxSeenSeqEnd),
                            watermark: wm, indexMaxSeqStart: prev.maxSeenSeqStart, rows: rows, recheckedRunning: rechecked)
    }

    private func fetchScopeRunningOnly(db: AppSQLite, scopeId: Int64, prev: ScopeWatermark,
                                       runningKeys: [RowKey]) -> FetchedScope? {
        var rechecked: [RowKey: ProjectedRow?] = [:]
        for key in runningKeys {
            var found: ProjectedRow?
            let ok = db.query(
                Self.projectedSelectSQL
                    + " WHERE scope_id = ?1 AND seq_start = ?2 AND item_type = 'tool_call' AND retired_by IS NULL LIMIT 1",
                [.int(key.scopeId), .int(key.seqStart)]
            ) { row in
                found = Self.readProjectedRow(row, fallbackSeqStart: key.seqStart)
            }
            guard ok else { return nil }
            rechecked[key] = found
        }
        return FetchedScope(scopeId: scopeId, kind: .runningRecheckOnly, watermark: prev,
                            indexMaxSeqStart: prev.maxSeenSeqStart, rows: [], recheckedRunning: rechecked)
    }

    private func parseProjectedRow(_ row: ProjectedRow, fallbackNow: Date) -> EventSummary? {
        guard row.isValid, row.itemType == "object" else { return nil }
        let timestamp: Date
        if let tsStr = row.timestamp, let parsed = parseISO(tsStr) {
            timestamp = parsed
        } else {
            timestamp = fallbackNow
        }

        let status = (row.status ?? "").lowercased()
        let isRunning = (status == "running" || status == "in_progress" || status == "pending")
        let name = (row.name ?? "").lowercased()
        let detailType = (row.detailType ?? "").lowercased()
        let isLargeOutput = row.outputBytes > Int64(Self.largeOutputThresholdBytes)

        // Read tool call (repeat-read check via hash only; path never stored; skip Windows paths)
        if detailType == "read" || name == "read_file" || name == "read" {
            let filePath = row.filePath ?? row.path
            let hash: Int? = filePath.flatMap { path -> Int? in
                guard !path.isEmpty, !M6CommandClassifier.isWindowsCommand(path) else { return nil }
                return path.hashValue
            }
            return EventSummary(
                timestamp: timestamp, isShell: false, isRunning: isRunning,
                m6Coordinator: false, grepRegression: false, findRegression: false,
                fixedJ12Regression: false, internalTmpLeak: false,
                readPathHash: hash, isLargeOutput: isLargeOutput
            )
        }

        // Shell command call
        let commandText = [row.command, row.cmd, row.inputCommand, row.inputCommandLine, row.inputCmd]
            .compactMap { $0 }
            .first { !$0.isEmpty }

        guard let cmd = commandText, !cmd.isEmpty else {
            return EventSummary(
                timestamp: timestamp, isShell: false, isRunning: isRunning,
                m6Coordinator: false, grepRegression: false, findRegression: false,
                fixedJ12Regression: false, internalTmpLeak: false,
                readPathHash: nil, isLargeOutput: isLargeOutput
            )
        }

        let cls = M6CommandClassifier.classify(cmd)
        return EventSummary(
            timestamp: timestamp,
            isShell: !cls.isWindowsCommand,
            isRunning: isRunning,
            m6Coordinator: !cls.isWindowsCommand && cls.m6CoordinatorUsed,
            grepRegression: !cls.isWindowsCommand && cls.grepRegression,
            findRegression: !cls.isWindowsCommand && cls.findRegression,
            fixedJ12Regression: !cls.isWindowsCommand && cls.fixedJ12Regression,
            internalTmpLeak: !cls.isWindowsCommand && cls.internalTmpLeak,
            readPathHash: nil,
            isLargeOutput: isLargeOutput
        )
    }

    private struct ScopeReadKey: Hashable {
        var scopeId: Int64
        var pathHash: Int
    }

    private func summarize(scannedScopes: Int, dbReadDurationMs: Double, now: Date) -> M6PaseoAuditSnapshot {
        var shellCommands = 0
        var m6Calls = 0
        var grepRegs = 0
        var findRegs = 0
        var j12Regs = 0
        var tmpLeaks = 0
        var largeOutputs = 0
        var readCounts: [ScopeReadKey: Int] = [:]

        for (key, ev) in events {
            if ev.isShell { shellCommands += 1 }
            if ev.m6Coordinator { m6Calls += 1 }
            if ev.grepRegression { grepRegs += 1 }
            if ev.findRegression { findRegs += 1 }
            if ev.fixedJ12Regression { j12Regs += 1 }
            if ev.internalTmpLeak { tmpLeaks += 1 }
            if ev.isLargeOutput { largeOutputs += 1 }
            if let h = ev.readPathHash {
                readCounts[ScopeReadKey(scopeId: key.scopeId, pathHash: h), default: 0] += 1
            }
        }

        let repeatReads = readCounts.values.reduce(0) { acc, c in acc + (c >= 3 ? c - 2 : 0) }

        return M6PaseoAuditSnapshot(
            available: true,
            grade: .estimatedReference,
            windowSeconds: windowSeconds,
            shellCommands1h: shellCommands,
            m6CoordinatorCalls1h: m6Calls,
            grepRegressions1h: grepRegs,
            findRegressions1h: findRegs,
            fixedJ12Regressions1h: j12Regs,
            internalTmpLeaks1h: tmpLeaks,
            repeatReads1h: repeatReads,
            largeOutputs1h: largeOutputs,
            scannedScopes: scannedScopes,
            dbReadDurationMs: dbReadDurationMs,
            updatedAt: now
        )
    }
}
