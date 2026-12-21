import Foundation

/// The context ring's words and colour band (Windows ContextUsage.cs Note, Limit, Level, the fill arithmetic and the
/// ring's percent text from TokenStripForm.Drawing.cs). Reading Claude's settings.json window is not here.
public enum ContextRingText {
    /// Claude 5 models' whole context window, used when no auto-compact window is set.
    public static let defaultClaudeWindow: Int64 = 1_000_000
    public static let middleFrom = 0.5
    public static let soonFrom = 0.8

    /// Green below half, amber below 80 %, red from there.
    public static func level(_ fill: Double) -> CacheBar.Level {
        fill >= soonFrom ? .soon : fill >= middleFrom ? .middle : .fresh
    }

    /// Lines beside the ring: the model's short name (left out when unknown) over the limit the ring is measured
    /// against ("Opus 5.5\n600K", "1M"). Nil without a limit.
    public static func note(model: String?, limit: Int64) -> String? {
        guard limit > 0 else { return nil }
        return (ModelNames.short(model).map { $0 + "\n" } ?? "") + limitText(limit)
    }

    /// The limit in thousands below a million and in millions from there: "272K", "999K", "1M", "1.5M".
    /// Thousands rounded half to even (C# Math.Round default), so 999,500 reads "1M".
    public static func limitText(_ limit: Int64) -> String {
        let thousands = (Double(limit) / 1000).rounded(.toNearestOrEven)
        return thousands >= 1000
            ? DotNetFormat.custom(thousands / 1000, minDecimals: 0, maxDecimals: 1) + "M"
            : DotNetFormat.fixed(thousands, decimals: 0) + "K"
    }

    /// Share of the window in use; nil when nothing is in use (ClaudeFill without the settings lookup).
    public static func fill(context: Int64, window: Int64) -> Double? {
        context > 0 ? Double(context) / Double(window) : nil
    }

    /// Codex: the last request's tokens against the log's context window; nil when either is unknown.
    public static func codexFill(used: Int64, window: Int64) -> Double? {
        window > 0 && used > 0 ? Double(used) / Double(window) : nil
    }

    /// Text inside the ring: "88%" (fill × 100 rounded half to even, not clamped).
    public static func percentText(_ fill: Double) -> String {
        DotNetFormat.fixed((fill * 100).rounded(.toNearestOrEven), decimals: 0) + "%"
    }

    /// The ring's sweep in degrees, clockwise from 12 o'clock: 360 × fill clamped to 0…1.
    public static func sweepDegrees(_ fill: Double) -> Double {
        360 * min(max(fill, 0), 1)
    }
}
