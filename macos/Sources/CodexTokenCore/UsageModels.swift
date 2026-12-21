import Foundation

/// One limit window (5 hours, a week, a month) as a service reports it: share used, when it starts over,
/// and whether it is reached. Mirrors the Windows overlay's rows (CodexWeekly.cs, WeeklyUsage.cs, OpenCodeGo.cs).
public struct LimitWindow: Equatable, Sendable {
    public let name: String
    public let percent: Int
    public let resetsAt: Date?
    public let reached: Bool

    public init(name: String, percent: Int, resetsAt: Date?, reached: Bool = false) {
        self.name = name
        self.percent = percent
        self.resetsAt = resetsAt
        self.reached = reached
    }
}

/// The latest reading of one source. A failed refresh keeps the last numbers and adds a problem line,
/// so a network blip never blanks the capsule (same rule as the Windows overlay).
public struct UsageReading: Equatable, Sendable {
    public var windows: [LimitWindow]
    public var problem: String?
    public var readAt: Date?
    public var retryAfter: TimeInterval?

    public init(windows: [LimitWindow] = [], problem: String? = nil, readAt: Date? = nil, retryAfter: TimeInterval? = nil) {
        self.windows = windows
        self.problem = problem
        self.readAt = readAt
        self.retryAfter = retryAfter
    }

    public func window(_ name: String) -> LimitWindow? { windows.first { $0.name == name } }

    /// New numbers replace the old ones; a problem without numbers keeps the old numbers.
    public func merged(with next: UsageReading) -> UsageReading {
        next.windows.isEmpty ? UsageReading(windows: windows, problem: next.problem, readAt: readAt, retryAfter: next.retryAfter) : next
    }
}

public enum UsageFormat {
    public static let korea = TimeZone(identifier: "Asia/Seoul")!

    /// Time to a reset: "40분" and "3시간" rounded up, hours up to two days ("31시간"), then whole days ("9일").
    /// Same rule as OpenCodeGoMonitor.Until on Windows.
    public static func until(_ left: TimeInterval) -> String {
        if left <= 0 { return "곧" }
        if left < 3600 { return "\(Int((left / 60).rounded(.up)))분" }
        if left < 2 * 86400 { return "\(Int((left / 3600).rounded(.up)))시간" }
        return "\(Int((left / 86400).rounded(.down)))일"
    }

    /// "12-12 (토) 10:12" in Korean time.
    public static func resetTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = korea
        formatter.dateFormat = "MM-dd (E) HH:mm"
        return formatter.string(from: date)
    }

    public static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = korea
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// "주간 21% · 6일 뒤 초기화 (12-12 (토) 10:12)"
    public static func line(_ window: LimitWindow, now: Date) -> String {
        var text = "\(window.name) \(min(max(window.percent, 0), 100))%"
        if window.reached { text += " (한도 도달)" }
        if let reset = window.resetsAt {
            text += " · \(until(reset.timeIntervalSince(now))) 뒤 초기화 (\(resetTime(reset)))"
        }
        return text
    }

    /// The name a window of this many minutes gets: 10080 → "주간", 300 → "5시간".
    public static func windowName(minutes: Int) -> String {
        switch minutes {
        case 10080: return "주간"
        case 43200, 44640: return "월간"
        case let m where m > 0 && m % 1440 == 0: return "\(m / 1440)일"
        case let m where m > 0 && m % 60 == 0: return "\(m / 60)시간"
        case let m where m > 0: return "\(m)분"
        default: return "?"
        }
    }
}

enum JSONValue {
    static func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    static func isoDate(_ value: Any?) -> Date? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        if let fast = parseRFC3339Fast(text) { return fast }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    /// Zero-allocation thread-safe RFC3339 parser (`YYYY-MM-DDTHH:MM:SS[.frac](Z|±HH:MM|±HHMM)`).
    /// Returns nil on non-standard inputs so `isoDate` falls back to `ISO8601DateFormatter`.
    private static func parseRFC3339Fast(_ text: String) -> Date? {
        let b = Array(text.utf8)
        // Minimum length: "2026-12-15T00:00:00Z" (20 bytes)
        guard b.count >= 20,
              b[4] == 0x2D, b[7] == 0x2D,
              (b[10] == 0x54 || b[10] == 0x74),
              b[13] == 0x3A, b[16] == 0x3A else { return nil }

        func d2(_ i: Int) -> Int? {
            let a = Int(b[i]) - 48, c = Int(b[i + 1]) - 48
            guard a >= 0, a <= 9, c >= 0, c <= 9 else { return nil }
            return a * 10 + c
        }
        guard let yHi = d2(0), let yLo = d2(2),
              let month = d2(5), let day = d2(8),
              let hour = d2(11), let minute = d2(14), let second = d2(17) else { return nil }
        let year = yHi * 100 + yLo
        guard month >= 1, month <= 12, hour <= 23, minute <= 59, second <= 59 else { return nil }
        let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
        let maxDay: Int
        switch month {
        case 2: maxDay = isLeap ? 29 : 28
        case 4, 6, 9, 11: maxDay = 30
        default: maxDay = 31
        }
        guard day >= 1, day <= maxDay else { return nil }

        var idx = 19
        var frac = 0.0
        if idx < b.count && b[idx] == 0x2E { // '.'
            idx += 1
            let fracStart = idx
            var scale = 0.1
            while idx < b.count && b[idx] >= 48 && b[idx] <= 57 {
                frac += Double(b[idx] - 48) * scale
                scale *= 0.1
                idx += 1
            }
            guard idx > fracStart else { return nil }
        }

        guard idx < b.count else { return nil }
        let tzOffsetSec: Int
        if b[idx] == 0x5A || b[idx] == 0x7A { // 'Z' / 'z'
            guard idx + 1 == b.count else { return nil }
            tzOffsetSec = 0
        } else if b[idx] == 0x2B || b[idx] == 0x2D { // '+' / '-'
            let sign = b[idx] == 0x2B ? 1 : -1
            idx += 1
            if idx + 5 == b.count && b[idx + 2] == 0x3A {
                guard let tzh = d2(idx), let tzm = d2(idx + 3), tzh <= 23, tzm <= 59 else { return nil }
                tzOffsetSec = sign * (tzh * 3600 + tzm * 60)
            } else if idx + 4 == b.count {
                guard let tzh = d2(idx), let tzm = d2(idx + 2), tzh <= 23, tzm <= 59 else { return nil }
                tzOffsetSec = sign * (tzh * 3600 + tzm * 60)
            } else {
                return nil
            }
        } else {
            return nil
        }

        // Howard Hinnant's civil-from-days inverse: days since 1970-01-01
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        let totalSec = Double(days) * 86400.0 + Double(hour * 3600 + minute * 60 + second - tzOffsetSec) + frac
        return Date(timeIntervalSince1970: totalSec)
    }

    /// Rounds half away from zero, like Math.Round(..., AwayFromZero) on Windows.
    static func percent(_ value: Double) -> Int { Int(value.rounded(.toNearestOrAwayFromZero)) }

    /// Rounds half to even, like plain Math.Round(double) on Windows (used for Claude's percent there).
    static func percentEven(_ value: Double) -> Int { Int(value.rounded(.toNearestOrEven)) }
}
