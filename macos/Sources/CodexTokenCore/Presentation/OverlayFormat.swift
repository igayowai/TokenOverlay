import Foundation

/// The overlay's text formats (Windows OverlayPresentation.cs:162-206, CacheStatus.JoinLines, the Ctrl list's header
/// and column parts). Every number uses the invariant culture, whatever the Mac's locale.
public enum OverlayFormat {
    /// The dash shown for a value that is not known.
    public static let noValue = "—"

    /// Tokens spent (user, 2026-11-11): under 1만 the count itself ("4,800"); below 1억 whole 만 ("207만", "4826만");
    /// from 1억 one decimal ("1.5억"). Rounded half away from zero, the step chosen on the rounded value, so
    /// 99,995,000 reads "1.0억".
    public static func tokenCount(_ value: Int64) -> String {
        if value < 10_000 { return DotNetFormat.grouped(value) }
        let man = DotNetFormat.roundAway(Double(value) / 10_000)
        return man < 10_000
            ? DotNetFormat.fixed(man, decimals: 0) + "만"
            : DotNetFormat.fixed(DotNetFormat.roundAway(Double(value) / 100_000_000, digits: 1), decimals: 1) + "억"
    }

    /// A context's size stays in k and M ("109.0k", "1.20M", "950").
    public static func contextCount(_ value: Int64) -> String {
        if value >= 1_000_000 { return DotNetFormat.fixed(Double(value) / 1_000_000, decimals: 2) + "M" }
        if value >= 1_000 { return DotNetFormat.fixed(Double(value) / 1_000, decimals: 1) + "k" }
        return DotNetFormat.grouped(value)
    }

    /// Whole seconds, rounded half away from zero: "12초", "1분 2초", from an hour "1시간 1분" (seconds dropped).
    public static func duration(_ seconds: Double) -> String {
        // NaN or a span past Int64 would trap here; .NET gives a garbage count there, the Mac reads 0.
        let rounded = DotNetFormat.roundAway(max(0, seconds))
        let total = rounded.isFinite && rounded < 9.2e18 ? Int64(rounded) : 0
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? "\(hours)시간 \(minutes)분" : minutes > 0 ? "\(minutes)분 \(rest)초" : "\(rest)초"
    }

    /// A count with thousands separators ("1,234"), or "—" (TurnPresentation.Count).
    public static func count(_ value: Int64?) -> String {
        value.map(DotNetFormat.grouped) ?? noValue
    }

    /// A rate with two decimals ("22.06"), as C# `ToString("0.00")`.
    public static func rate(_ value: Double) -> String {
        DotNetFormat.fixed(value, decimals: 2)
    }

    /// A thread id cut for the capsule and the menu: the first 4 and last 6 characters around "…" when longer than
    /// `maximumLength` (12); line breaks removed. Lengths count UTF-16 units, as .NET strings do.
    public static func shortThreadID(_ threadID: String, maximumLength: Int = 12) -> String {
        let line = singleLine(threadID)
        let units = Array(line.utf16)
        if units.count <= maximumLength { return line }
        if maximumLength <= 1 { return maximumLength == 1 ? "…" : "" }
        let prefixLength = min(4, maximumLength - 1)
        let suffixLength = min(6, maximumLength - prefixLength - 1)
        return String(decoding: units[..<prefixLength], as: UTF16.self) + "…"
            + String(decoding: units[(units.count - suffixLength)...], as: UTF16.self)
    }

    /// Text with "\r" and "\n" removed (SanitizeSingleLine).
    public static func singleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }

    /// The lines that are not nil or empty, joined with "\n"; nil when none is left (CacheStatus.JoinLines).
    public static func joinLines(_ lines: String?...) -> String? {
        joinLines(lines)
    }

    public static func joinLines(_ lines: [String?]) -> String? {
        let kept = lines.compactMap { $0 }.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : kept.joined(separator: "\n")
    }

    // MARK: Ctrl list (recent turns) and details panel

    /// Title of the recent-turn list.
    public static let historyTitle = "최근 턴"
    /// Appended to the list's title while a click keeps it open.
    public static let pinnedSuffix = " · 고정됨"
    /// Title of the details panel opened by a click on the capsule.
    public static let detailsTitle = "완료 턴 통계"
    /// Column header: when | tokens | time | whole-turn rate | model-request rate | cache | model name.
    public static let historyHeader = ["", "소모", "시간", "전체", "모델", "캐시", "모델명"]
    /// The six fixed columns' widths as parts of `historyColumnPartsTotal`; the parts left over sit before the name.
    public static let historyColumnParts = [11, 14, 21, 18, 14, 15]
    public static let historyColumnPartsTotal = 95
    /// A two-part time ("11분 38초") gets a slot this wide for its seconds, so 분 and 초 each line up.
    public static let historySecondsSlot = " 00초"

    /// The footer split into its panel rows (HistoryFooterLines); empty without a footer.
    public static func footerLines(_ footer: String?) -> [String] {
        guard let footer, !footer.isEmpty else { return [] }
        return footer.components(separatedBy: "\n")
    }
}
