import Darwin
import Foundation

// Small helpers the other apps' readers share. They copy the Windows overlay's own (pc/tokenoverlay-main e0e3e10):
// ModelNames.Short (TurnStatistics.cs:504-527), ContextUsage.Note (ContextUsage.cs:28-32),
// OverlayPresentationBuilder.FormatTokenCount (OverlayPresentation.cs:162-169), ClaudeTurnReader.RestoreFloor
// (ClaudeDesktop.cs:259) and .NET's "0.00" formatting. Kept under their own names so the turn/capsule ports can
// bring their public versions without a clash.
enum AppText {
    /// A request writing at least this many tokens to the cache, more than half its context, marks the turn rebuilt.
    static let restoreFloor: Int64 = 20_000

    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5", "gpt-6-astra" → "6 Astra".
    static func shortModel(_ id: String?) -> String? {
        guard let id, !id.allSatisfy(\.isWhitespace) else { return nil }
        let several = id.hasSuffix("+")
        var name = Substring(id)
        while name.hasSuffix("+") { name = name.dropLast() }
        if let bracket = name.firstIndex(of: "["), bracket > name.startIndex { name = name[..<bracket] }
        for prefix in ["claude-", "gpt-"] where name.lowercased().hasPrefix(prefix) {
            name = name.dropFirst(prefix.count)
            break
        }
        let parts = name.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
            .filter { !($0.utf16.count == 8 && allDigits($0)) }
        var text = ""
        for (i, part) in parts.enumerated() {
            let number = allDigits(part)
            if i > 0 { text += number && allDigits(parts[i - 1]) ? "." : " " }
            text += number ? part : upperFirst(part)
        }
        return text.isEmpty ? nil : text + (several ? "+" : "")
    }

    /// Normalizes a reasoning effort string ("High" → "high", "(XHigh)" → "xhigh"); nil for empty/"default"/invalid.
    static func normalizedEffort(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("(") && s.hasSuffix(")") && s.count >= 2 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = s.lowercased()
        guard !lower.isEmpty, lower != "default", lower.count <= 20,
              lower.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E && $0 != "(" && $0 != ")" }) else {
            return nil
        }
        return lower
    }

    /// Parenthesized reasoning effort line ("high" → "(high)"), or nil when absent/invalid.
    static func effortLine(_ raw: String?) -> String? {
        normalizedEffort(raw).map { "(\($0))" }
    }

    /// True when the last line of `ringNote` is already a parenthesized reasoning-effort line.
    static func hasEffortLine(_ ringNote: String) -> Bool {
        guard let last = ringNote.split(separator: "\n", omittingEmptySubsequences: false).last else { return false }
        return last.hasPrefix("(") && last.hasSuffix(")") && last.count >= 3
    }

    /// Appends `(<effort>)` to `ringNote` when `ringNote` is present and does not already end with an effort line.
    static func appendingEffort(_ effort: String?, to ringNote: String?) -> String? {
        guard let ringNote, !ringNote.isEmpty, let tag = effortLine(effort) else { return ringNote }
        return hasEffortLine(ringNote) ? ringNote : ringNote + "\n" + tag
    }

    /// Replaces an existing trailing effort line in `ringNote`, or appends one if absent.
    static func replacingEffort(_ effort: String?, in ringNote: String?) -> String? {
        guard let ringNote, !ringNote.isEmpty, let tag = effortLine(effort) else { return ringNote }
        var lines = ringNote.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let last = lines.last, last.hasPrefix("(") && last.hasSuffix(")") && last.count >= 3 {
            lines[lines.count - 1] = tag
        } else {
            lines.append(tag)
        }
        return lines.joined(separator: "\n")
    }

    /// The lines under the ring: the model's short name (left out when unknown), the limit (in thousands below a
    /// million and in millions from there), and an optional parenthesized reasoning level ("Opus 5.5\n600K\n(high)").
    /// Nil without a limit.
    static func ringNote(model: String?, limit: Int64, effort: String? = nil) -> String? {
        ringNote(model: model, displayName: nil, limit: limit, effort: effort)
    }

    static func ringNote(model: String?, displayName: String?, limit: Int64, effort: String? = nil) -> String? {
        guard limit > 0 else { return nil }
        let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (trimmed?.isEmpty == false ? trimmed : nil) ?? shortModel(model)
        return [label, limitText(limit), effortLine(effort)].compactMap { $0 }.joined(separator: "\n")
    }

    /// Ring note with a status line (e.g. "압축됨") instead of the numeric limit, preserving model name and effort.
    static func ringNote(model: String?, status: String, effort: String? = nil) -> String {
        [shortModel(model), status, effortLine(effort)].compactMap { $0 }.joined(separator: "\n")
    }

    static func limitText(_ limit: Int64) -> String {
        let thousands = (Double(limit) / 1000).rounded(.toNearestOrEven)
        if thousands >= 1000 { return dotNet(thousands / 1000, maxDecimals: 1) + "M" }
        return String(Int64(thousands)) + "K"
    }

    /// <1만 → "4,800"; <1억 → "207만"; else "1.2억" (half away from zero, as Windows rounds).
    static func tokenCount(_ value: Int64) -> String {
        if value < 10_000 {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.numberStyle = .decimal
            formatter.groupingSeparator = ","
            formatter.usesGroupingSeparator = true
            return formatter.string(from: NSNumber(value: value)) ?? String(value)
        }
        let man = (Double(value) / 10_000).rounded(.toNearestOrAwayFromZero)
        if man < 10_000 { return String(Int64(man)) + "만" }
        return fixed((Double(value) / 100_000_000 * 10).rounded(.toNearestOrAwayFromZero) / 10, 1) + "억"
    }

    /// .NET's custom "0.00"-style formatting of a double: 15 significant digits, then half away from zero.
    static func fixed(_ value: Double, _ decimals: Int) -> String {
        guard value.isFinite else { return value.isNaN ? "NaN" : value > 0 ? "∞" : "-∞" }
        let rounded = decimalRound(value, decimals)
        return String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), rounded)
    }

    /// .NET "0.#"-style: up to `maxDecimals` decimals, trailing zeros dropped.
    static func dotNet(_ value: Double, maxDecimals: Int) -> String {
        var text = fixed(value, maxDecimals)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    private static func decimalRound(_ value: Double, _ decimals: Int) -> Double {
        let digits = String(format: "%.14e", locale: Locale(identifier: "en_US_POSIX"), value)
        guard var decimal = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return value }
        var result = Decimal()
        NSDecimalRound(&result, &decimal, decimals, .plain)
        return NSDecimalNumber(decimal: result).doubleValue
    }

    static func allDigits(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal }
    }

    static func isDigit(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && c.unicodeScalars.first!.properties.numericType == .decimal
    }

    static func upperFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// First `count` UTF-16 units, as C# `line[..count]` takes them.
    static func head(_ line: String, _ count: Int) -> String {
        let units = line.utf16
        if units.count <= count { return line }
        return String(decoding: Array(units.prefix(count)), as: UTF16.self)
    }
}

/// JSON values as System.Text.Json reads them: integers only from integral numbers, strings only from strings.
enum AppJSON {
    static func object(_ data: Data, json5: Bool = false) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: json5 ? [.json5Allowed, .fragmentsAllowed] : [.fragmentsAllowed])
    }

    static func object(_ text: String) -> Any? {
        guard let data = text.data(using: .utf8) else { return nil }
        return object(data)
    }

    /// TryGetInt64: a whole number in range; not a bool, not a number with a fraction or exponent.
    static func int64(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let type = String(cString: number.objCType)
        if type == "d" || type == "f" { return nil }
        return number.int64Value
    }

    static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    static func string(_ value: Any?) -> String? { value as? String }

    static func dict(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
}

/// File facts the readers compare to tell whether a file changed.
struct AppFileStamp: Equatable {
    var size: Int64
    var modified: Date

    static func of(_ path: String) -> AppFileStamp? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return from(st)
    }

    static func dirStamp(_ path: String) -> AppFileStamp? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return from(st)
    }

    static func from(_ st: stat) -> AppFileStamp {
        let seconds = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000
        return AppFileStamp(size: Int64(st.st_size), modified: Date(timeIntervalSince1970: seconds))
    }
}

/// Directory inode metadata stamp used by APFS-safe empty-directory caches (`mtime` + `ctime` at nanosecond precision).
struct AppDirMetaStamp: Equatable {
    let mtimeSec: Int
    let mtimeNsec: Int
    let ctimeSec: Int
    let ctimeNsec: Int

    init(_ st: stat) {
        mtimeSec = st.st_mtimespec.tv_sec
        mtimeNsec = st.st_mtimespec.tv_nsec
        ctimeSec = st.st_ctimespec.tv_sec
        ctimeNsec = st.st_ctimespec.tv_nsec
    }
}

/// Zero-allocation POSIX `dirent` name checks for hot directory scans.
enum AppDirent {
    @inline(__always)
    static func isDotOrDotDot(_ ptr: UnsafePointer<CChar>, len: Int) -> Bool {
        if len == 1 { return UInt8(bitPattern: ptr[0]) == 0x2E }
        if len == 2 { return UInt8(bitPattern: ptr[0]) == 0x2E && UInt8(bitPattern: ptr[1]) == 0x2E }
        return false
    }

    /// Case-insensitive ASCII `.jsonl` suffix check (`name.lowercased().hasSuffix(".jsonl")`, `len >= 6`).
    @inline(__always)
    static func hasJsonlSuffixIgnoreCase(_ ptr: UnsafePointer<CChar>, len: Int) -> Bool {
        guard len >= 6 else { return false }
        let b0 = UInt8(bitPattern: ptr[len - 6])
        let b1 = UInt8(bitPattern: ptr[len - 5])
        let b2 = UInt8(bitPattern: ptr[len - 4])
        let b3 = UInt8(bitPattern: ptr[len - 3])
        let b4 = UInt8(bitPattern: ptr[len - 2])
        let b5 = UInt8(bitPattern: ptr[len - 1])
        return b0 == 0x2E
            && (b1 | 0x20) == 0x6A
            && (b2 | 0x20) == 0x73
            && (b3 | 0x20) == 0x6F
            && (b4 | 0x20) == 0x6E
            && (b5 | 0x20) == 0x6C
    }

    /// Case-insensitive ASCII `.jsonl` suffix check on a Swift `String`.
    @inline(__always)
    static func hasJsonlSuffixIgnoreCase(_ name: String) -> Bool {
        let utf8 = name.utf8
        guard utf8.count >= 6 else { return false }
        let idx = utf8.index(utf8.endIndex, offsetBy: -6)
        let b0 = utf8[idx]
        let b1 = utf8[utf8.index(after: idx)]
        let b2 = utf8[utf8.index(idx, offsetBy: 2)]
        let b3 = utf8[utf8.index(idx, offsetBy: 3)]
        let b4 = utf8[utf8.index(idx, offsetBy: 4)]
        let b5 = utf8[utf8.index(idx, offsetBy: 5)]
        return b0 == 0x2E
            && (b1 | 0x20) == 0x6A
            && (b2 | 0x20) == 0x73
            && (b3 | 0x20) == 0x6F
            && (b4 | 0x20) == 0x6E
            && (b5 | 0x20) == 0x6C
    }

    /// Exact lowercase ASCII `.jsonl` suffix check (`name.hasSuffix(".jsonl")`, `len >= 6`).
    @inline(__always)
    static func hasExactJsonlSuffix(_ ptr: UnsafePointer<CChar>, len: Int) -> Bool {
        guard len >= 6 else { return false }
        return UInt8(bitPattern: ptr[len - 6]) == 0x2E
            && UInt8(bitPattern: ptr[len - 5]) == 0x6A
            && UInt8(bitPattern: ptr[len - 4]) == 0x73
            && UInt8(bitPattern: ptr[len - 3]) == 0x6F
            && UInt8(bitPattern: ptr[len - 2]) == 0x6E
            && UInt8(bitPattern: ptr[len - 1]) == 0x6C
    }

    /// Exact match for `(name as NSString).pathExtension == "jsonl"` on a single filename component:
    /// ends in exact lowercase `".jsonl"` AND is not `".jsonl"`, `"..jsonl"`, or `"...jsonl"`
    /// (matching macOS Foundation `NSString.pathExtension`, where `"....jsonl"` has extension `"jsonl"`).
    @inline(__always)
    static func hasExactJsonlExtension(_ ptr: UnsafePointer<CChar>, len: Int) -> Bool {
        guard len >= 7, hasExactJsonlSuffix(ptr, len: len) else { return false }
        let prefixLen = len - 6
        if prefixLen == 1 { return UInt8(bitPattern: ptr[0]) != 0x2E }
        if prefixLen == 2 { return UInt8(bitPattern: ptr[0]) != 0x2E || UInt8(bitPattern: ptr[1]) != 0x2E }
        return true
    }

    @inline(__always)
    static func hasExactJsonlExtension(_ name: String) -> Bool {
        let utf8 = name.utf8
        let len = utf8.count
        guard len >= 7 else { return false }
        return name.withCString { ptr in
            var actualLen = 0
            while actualLen < len && ptr[actualLen] != 0 { actualLen += 1 }
            guard actualLen == len else {
                // Embedded NUL fallback: inspect raw UTF-8 bytes directly.
                let bytes = Array(utf8)
                guard bytes[len - 6] == 0x2E
                    && bytes[len - 5] == 0x6A
                    && bytes[len - 4] == 0x73
                    && bytes[len - 3] == 0x6F
                    && bytes[len - 2] == 0x6E
                    && bytes[len - 1] == 0x6C else { return false }
                let prefixLen = len - 6
                if prefixLen == 1 { return bytes[0] != 0x2E }
                if prefixLen == 2 { return bytes[0] != 0x2E || bytes[1] != 0x2E }
                return true
            }
            return hasExactJsonlExtension(ptr, len: len)
        }
    }
}

enum AppPaths {
    static var home: String { NSHomeDirectory() }

    static func join(_ parts: String...) -> String {
        parts.dropFirst().reduce(parts.first ?? "") { ($0 as NSString).appendingPathComponent($1) }
    }

    static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    static func isFile(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
    }

    static func children(_ path: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: path))?.sorted() ?? []
    }

    private struct DirID: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    static let maxLogBytes: Int64 = 2 * 1024 * 1024

    /// Appends `data` to `path`, rotating an existing file over `maxBytes` to `path + ".old"` once before writing.
    static func appendLog(_ data: Data, to path: String, maxBytes: Int64 = maxLogBytes) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let stamp = AppFileStamp.of(path), stamp.size > maxBytes {
            let backup = path + ".old"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: backup, isDirectory: &isDir) {
                if !isDir.boolValue {
                    _ = unlink(backup)
                    try? fm.moveItem(atPath: path, toPath: backup)
                }
            } else {
                try? fm.moveItem(atPath: path, toPath: backup)
            }
        }
        if let handle = FileHandle(forWritingAtPath: path) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            fm.createFile(atPath: path, contents: data)
        }
    }

    /// Recursively lists files under `root` whose names end in `suffix` using POSIX opendir/readdir/fstatat,
    /// avoiding Foundation's enumerator, full-path kernel lookups, and non-matching String allocations.
    /// Follows symlinked directories safely by tracking visited `(dev, ino)` pairs to prevent cycles.
    static func walkFiles(under root: String, suffix: String) -> [(path: String, stamp: AppFileStamp)] {
        walkFilesWithMeta(under: root, suffix: suffix).files
    }

    /// Same as `walkFiles(under:suffix:)`, plus `hasSymlinks` when any symlink entry (including broken links and
    /// non-matching file symlinks) exists anywhere under `root` so FSEvents watchers fall back safely.
    static func walkFilesWithMeta(under root: String, suffix: String) -> (files: [(path: String, stamp: AppFileStamp)], hasSymlinks: Bool) {
        var rootStat = stat()
        guard stat(root, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else { return ([], false) }
        var visitedDirs: Set<DirID> = [DirID(dev: rootStat.st_dev, ino: rootStat.st_ino)]
        var found: [(path: String, stamp: AppFileStamp)] = []
        var hasSymlinks = false
        var stack = [root]
        while let dir = stack.popLast() {
            guard let handle = opendir(dir) else { continue }
            defer { closedir(handle) }
            let fd = dirfd(handle)
            let base = dir.hasSuffix("/") ? dir : dir + "/"
            while let entry = readdir(handle) {
                let kind = Int32(entry.pointee.d_type)
                withUnsafePointer(to: entry.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { namePtr in
                        if namePtr[0] == 0x2E && (namePtr[1] == 0 || (namePtr[1] == 0x2E && namePtr[2] == 0)) { return }
                        let name = String(cString: namePtr)
                        if kind == DT_DIR {
                            var st = stat()
                            if fstatat(fd, namePtr, &st, 0) == 0, (st.st_mode & S_IFMT) == S_IFDIR,
                               visitedDirs.insert(DirID(dev: st.st_dev, ino: st.st_ino)).inserted {
                                stack.append(base + name)
                            }
                        } else if kind == DT_REG {
                            guard name.hasSuffix(suffix) else { return }
                            var st = stat()
                            if fstatat(fd, namePtr, &st, 0) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                                found.append((base + name, AppFileStamp.from(st)))
                            }
                        } else if kind == DT_LNK {
                            hasSymlinks = true
                            var st = stat()
                            guard fstatat(fd, namePtr, &st, 0) == 0 else { return }
                            let targetMode = st.st_mode & S_IFMT
                            let fullPath = base + name
                            if targetMode == S_IFDIR {
                                if visitedDirs.insert(DirID(dev: st.st_dev, ino: st.st_ino)).inserted {
                                    stack.append(fullPath)
                                }
                            } else if targetMode == S_IFREG, name.hasSuffix(suffix) {
                                found.append((fullPath, AppFileStamp.from(st)))
                            }
                        } else {
                            var lst = stat()
                            guard fstatat(fd, namePtr, &lst, AT_SYMLINK_NOFOLLOW) == 0 else { return }
                            let mode = lst.st_mode & S_IFMT
                            if mode == S_IFDIR {
                                if visitedDirs.insert(DirID(dev: lst.st_dev, ino: lst.st_ino)).inserted {
                                    stack.append(base + name)
                                }
                            } else if mode == S_IFREG {
                                if name.hasSuffix(suffix) { found.append((base + name, AppFileStamp.from(lst))) }
                            } else if mode == S_IFLNK {
                                hasSymlinks = true
                                var st = stat()
                                guard fstatat(fd, namePtr, &st, 0) == 0 else { return }
                                let targetMode = st.st_mode & S_IFMT
                                let fullPath = base + name
                                if targetMode == S_IFDIR {
                                    if visitedDirs.insert(DirID(dev: st.st_dev, ino: st.st_ino)).inserted {
                                        stack.append(fullPath)
                                    }
                                } else if targetMode == S_IFREG, name.hasSuffix(suffix) {
                                    found.append((fullPath, AppFileStamp.from(st)))
                                }
                            }
                        }
                    }
                }
            }
        }
        return (found, hasSymlinks)
    }
}
