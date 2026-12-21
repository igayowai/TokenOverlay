import Foundation

// Small helpers the Codex readers share. They copy the System.Text.Json behaviour the Windows overlay relies on,
// so a line Windows counts as damaged is damaged here too:
// - a property read on something that is not an object throws (JsonElement.TryGetProperty on a non-object);
// - a number read on a present value that is not a number (null, string, bool) throws (TryGetInt64 on another kind);
// - a number that is not a whole Int64 reads as missing (TryGetInt64 returns false).

enum CodexJSONError: Error {
    case notObject, notNumber, notInteger
}

enum CodexJSON {
    static func parse(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func object(_ value: Any) throws -> [String: Any] {
        guard let object = value as? [String: Any] else { throw CodexJSONError.notObject }
        return object
    }

    /// Text(element, key): the string value, nil when absent or of another kind; throws when `value` is not an object.
    static func text(_ value: Any, _ key: String) throws -> String? {
        try object(value)[key] as? String
    }

    /// Number(element, key): nil when absent or not a whole Int64; throws when present and not a number.
    static func number(_ value: Any, _ key: String) throws -> Int64? {
        guard let found = try object(value)[key] else { return nil }
        return try tryInt64(found)
    }

    /// JsonElement.GetInt64: throws when not a number or not a whole Int64.
    static func int64(_ value: Any) throws -> Int64 {
        guard let number = try tryInt64(value) else { throw CodexJSONError.notInteger }
        return number
    }

    static func tryInt64(_ value: Any) throws -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw CodexJSONError.notNumber
        }
        if let decimal = number as? NSDecimalNumber {
            let whole = decimal.int64Value
            return NSDecimalNumber(value: whole).compare(decimal) == .orderedSame ? whole : nil
        }
        if CFNumberIsFloatType(number) { return nil }
        if String(cString: number.objCType) == "Q", number.uint64Value > UInt64(Int64.max) { return nil }
        return number.int64Value
    }

    /// A JSON string as System.Text.Json writes it by default (JavaScriptEncoder.Default): quotes, HTML-sensitive
    /// characters, '+', '`' and everything outside printable ASCII as \uXXXX (upper-case hex).
    static func quoted(_ text: String) -> String {
        var out = "\""
        for unit in text.utf16 {
            switch unit {
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x22, 0x26, 0x27, 0x2B, 0x3C, 0x3E, 0x60:
                out += String(format: "\\u%04X", unit)
            case 0x20...0x7E:
                out.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            default:
                out += String(format: "\\u%04X", unit)
            }
        }
        return out + "\""
    }

    /// A double as System.Text.Json writes it (shortest round-trip form, no ".0" on whole numbers).
    static func number(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)"
    }
}

/// Timestamps of Codex logs ("2026-10-05T00:00:00.123Z"). Parsed to whole 100 ns ticks so the same text always
/// gives the same Date, and written back as .NET's round-trip "o" form ("2026-10-05T00:00:00.1230000+00:00").
enum CodexTime {
    static func parse(_ text: String?) -> Date? {
        guard let text else { return nil }
        let b = Array(text.utf8)
        var i = 0
        func digits(_ count: Int) -> Int? {
            guard i + count <= b.count else { return nil }
            var value = 0
            for _ in 0..<count {
                let c = b[i]
                guard c >= 0x30, c <= 0x39 else { return nil }
                value = value * 10 + Int(c - 0x30)
                i += 1
            }
            return value
        }
        func expect(_ c: UInt8) -> Bool {
            guard i < b.count, b[i] == c else { return false }
            i += 1
            return true
        }
        while i < b.count, b[i] == 0x20 { i += 1 }
        guard let year = digits(4), expect(0x2D), let month = digits(2), expect(0x2D), let day = digits(2) else { return nil }
        guard i < b.count, b[i] == 0x54 || b[i] == 0x74 || b[i] == 0x20 else { return nil }
        i += 1
        guard let hour = digits(2), expect(0x3A), let minute = digits(2) else { return nil }
        var second = 0
        var ticks: Int64 = 0
        if expect(0x3A) {
            guard let s = digits(2) else { return nil }
            second = s
            if i < b.count, b[i] == 0x2E || b[i] == 0x2C {
                i += 1
                var count = 0
                while i < b.count, b[i] >= 0x30, b[i] <= 0x39 {
                    if count < 7 { ticks = ticks * 10 + Int64(b[i] - 0x30) }
                    count += 1
                    i += 1
                }
                guard count > 0 else { return nil }
                if count < 7 { for _ in count..<7 { ticks *= 10 } }
            }
        }
        var offsetSeconds = 0
        if i < b.count {
            if b[i] == 0x5A || b[i] == 0x7A {
                i += 1
            } else if b[i] == 0x2B || b[i] == 0x2D {
                let sign = b[i] == 0x2D ? -1 : 1
                i += 1
                guard let oh = digits(2) else { return nil }
                var om = 0
                if expect(0x3A) {
                    guard let m = digits(2) else { return nil }
                    om = m
                } else if let m = digits(2) {
                    om = m
                }
                offsetSeconds = sign * (oh * 3600 + om * 60)
            }
        }
        while i < b.count, b[i] == 0x20 { i += 1 }
        guard i == b.count, (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60 else {
            return nil
        }
        let seconds = Int64(daysFromCivil(year, month, day)) * 86_400 + Int64(hour * 3600 + minute * 60 + second)
            - Int64(offsetSeconds)
        return Date(timeIntervalSince1970: Double(seconds) + Double(ticks) / 10_000_000)
    }

    static func roundTrip(_ date: Date) -> String {
        let t = date.timeIntervalSince1970
        var seconds = Int64(t.rounded(.down))
        var micros = Int64(((t - Double(seconds)) * 1_000_000).rounded())
        if micros >= 1_000_000 { seconds += 1; micros -= 1_000_000 }
        let days = Int(floorDiv(seconds, 86_400))
        let rest = Int(seconds - Int64(days) * 86_400)
        let (y, m, d) = civilFromDays(days)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%07lld+00:00",
                      y, m, d, rest / 3600, rest / 60 % 60, rest % 60, micros * 10)
    }

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        a >= 0 ? a / b : -((-a + b - 1) / b)
    }

    // Howard Hinnant's days_from_civil / civil_from_days.
    private static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func civilFromDays(_ days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }
}

/// Byte searches on a line's head (Span.IndexOf / StartsWith in the Windows reader).
extension UnsafeBufferPointer where Element == UInt8 {
    func index(of needle: [UInt8], from start: Int = 0, to end: Int? = nil) -> Int? {
        let stop = Swift.min(end ?? count, count)
        guard let base = baseAddress, start <= stop, !needle.isEmpty, stop - start >= needle.count else { return nil }
        return needle.withUnsafeBufferPointer { n -> Int? in
            guard let found = memmem(base + start, stop - start, n.baseAddress!, needle.count) else { return nil }
            return base.distance(to: found.assumingMemoryBound(to: UInt8.self))
        }
    }

    func index(of byte: UInt8, from start: Int = 0, to end: Int? = nil) -> Int? {
        let stop = Swift.min(end ?? count, count)
        guard let base = baseAddress, start < stop else { return nil }
        guard let found = memchr(base + start, Int32(byte), stop - start) else { return nil }
        return base.distance(to: found.assumingMemoryBound(to: UInt8.self))
    }

    func lastIndex(of byte: UInt8, before end: Int) -> Int? {
        var i = Swift.min(end, count) - 1
        while i >= 0 {
            if self[i] == byte { return i }
            i -= 1
        }
        return nil
    }

    func hasPrefix(_ prefix: [UInt8], at start: Int = 0) -> Bool {
        guard start >= 0, count - start >= prefix.count else { return false }
        for (k, byte) in prefix.enumerated() where self[start + k] != byte { return false }
        return true
    }

    func equals(_ other: [UInt8], from start: Int, to end: Int) -> Bool {
        guard end - start == other.count else { return false }
        return hasPrefix(other, at: start)
    }

    func string(from start: Int, to end: Int) -> String {
        guard start < end else { return "" }
        return String(decoding: UnsafeBufferPointer(rebasing: self[start..<end]), as: UTF8.self)
    }
}

/// Short texts the Codex capsule needs (ports of ModelNames.Short, ContextUsage.Note, ShortThreadId). Internal: the
/// presentation layer has its own copies for every app; these keep the Codex part self-contained.
enum CodexText {
    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5", "gpt-6-astra" → "6 Astra".
    static func shortModelName(_ id: String?) -> String? {
        guard let id, !id.allSatisfy(\.isWhitespace) else { return nil }
        let several = id.hasSuffix("+")
        var name = id
        while name.hasSuffix("+") { name.removeLast() }
        if let bracket = name.firstIndex(of: "["), bracket > name.startIndex { name = String(name[..<bracket]) }
        for prefix in ["claude-", "gpt-"] where name.lowercased().hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
            break
        }
        func isDigits(_ part: Substring) -> Bool {
            part.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal }
        }
        let parts = name.split(separator: "-", omittingEmptySubsequences: true)
            .filter { !($0.utf16.count == 8 && isDigits($0)) }
        var text = ""
        for (i, part) in parts.enumerated() {
            let number = isDigits(part)
            if i > 0 { text += number && isDigits(parts[i - 1]) ? "." : " " }
            text += number ? String(part) : part.prefix(1).uppercased() + part.dropFirst()
        }
        return text.isEmpty ? nil : text + (several ? "+" : "")
    }

    /// ContextUsage.Note: "6 Astra\n272K", "6 Astra\n272K\n(high)", "1M"; nil without a limit.
    static func contextNote(model: String?, limit: Int64, effort: String? = nil) -> String? {
        guard limit > 0 else { return nil }
        return [shortModelName(model), limitText(limit), AppText.effortLine(effort)].compactMap { $0 }.joined(separator: "\n")
    }

    static func limitText(_ limit: Int64) -> String {
        let thousands = (Double(limit) / 1000).rounded(.toNearestOrEven)
        if thousands >= 1000 {
            // .NET "0.#": one decimal at most, midpoint away from zero.
            let millions = (thousands / 1000 * 10).rounded(.toNearestOrAwayFromZero) / 10
            return CodexJSON.number(millions) + "M"
        }
        return String(Int64(thousands)) + "K"
    }

    /// OverlayPresentationBuilder.ShortThreadId: first 4 + "…" + last 6 when longer than 12.
    static func shortThreadID(_ id: String, maximumLength: Int = 12) -> String {
        let single = id.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        let units = Array(single.utf16)
        guard units.count > maximumLength else { return single }
        if maximumLength <= 1 { return maximumLength == 1 ? "…" : "" }
        let prefix = min(4, maximumLength - 1)
        let suffix = min(6, maximumLength - prefix - 1)
        return String(decoding: units[0..<prefix], as: UTF16.self) + "…"
            + String(decoding: units[(units.count - suffix)...], as: UTF16.self)
    }
}
