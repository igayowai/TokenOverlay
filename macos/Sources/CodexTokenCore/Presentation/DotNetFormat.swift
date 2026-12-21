import Foundation

/// Number text exactly as the Windows overlay's .NET code writes it with the invariant culture, whatever the Mac's
/// locale: `.` decimal point, `,` grouping.
///
/// .NET custom formats ("0", "0.0", "0.00", "0.#") on a double first take 15 significant digits
/// (`DoublePrecisionCustomFormat`, correctly rounded), then cut them at the wanted decimal with half-up on those digits
/// (`Number.RoundNumber`, `isCorrectlyRounded: false`). So 22.055 (stored as 22.05499999999999971…) reads "22.06" and
/// 1.25 with "0.0" reads "1.3", where `String(format: "%.2f")` would give "22.05" and "1.2".
enum DotNetFormat {
    /// C# `value.ToString("0.00")` with `decimals` zeros after the point ("0" when 0).
    static func fixed(_ value: Double, decimals: Int) -> String {
        custom(value, minDecimals: decimals, maxDecimals: decimals)
    }

    /// C# custom format with `minDecimals` "0" places then `maxDecimals - minDecimals` "#" places ("0.#" = 0, 1).
    static func custom(_ value: Double, minDecimals: Int, maxDecimals: Int) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        // 15 significant digits, correctly rounded: "d.dddddddddddddde±x".
        let scientific = String(format: "%.14e", abs(value))
        let pieces = scientific.split(separator: "e")
        var digits = pieces[0].compactMap { $0.wholeNumberValue }
        // Digits before the decimal point.
        var scale = (Int(pieces[1]) ?? 0) + 1
        let keep = scale + maxDecimals
        if keep < 0 {
            digits = []
        } else if keep < digits.count {
            let roundUp = digits[keep] >= 5
            digits = Array(digits[..<keep])
            if roundUp {
                var index = keep - 1
                while index >= 0 && digits[index] == 9 {
                    digits[index] = 0
                    index -= 1
                }
                if index >= 0 {
                    digits[index] += 1
                } else {
                    digits.insert(1, at: 0)
                    scale += 1
                }
            }
        }
        func digit(_ index: Int) -> Int { index >= 0 && index < digits.count ? digits[index] : 0 }
        var whole = scale > 0 ? (0..<scale).map { String(digit($0)) }.joined() : "0"
        // A number below 1 leaves "0"; leading zeros from a carry are not possible (the first digit is never 0 unless all are).
        if whole.count > 1 && whole.hasPrefix("0") {
            whole = String(whole.drop { $0 == "0" })
            if whole.isEmpty { whole = "0" }
        }
        var fraction = (0..<maxDecimals).map { String(digit(scale + $0)) }
        while fraction.count > minDecimals && fraction.last == "0" { fraction.removeLast() }
        let body = fraction.isEmpty ? whole : whole + "." + fraction.joined()
        let isZero = !body.contains { $0 != "0" && $0 != "." }
        return value < 0 && !isZero ? "-" + body : body
    }

    /// C# `n.ToString("N0", CultureInfo.InvariantCulture)`: "1,234".
    static func grouped(_ value: Int64) -> String {
        let plain = String(value.magnitude)
        var out = ""
        for (index, character) in plain.enumerated() {
            if index > 0 && (plain.count - index) % 3 == 0 { out.append(",") }
            out.append(character)
        }
        return value < 0 ? "-" + out : out
    }

    /// C# `Math.Round(value, digits, MidpointRounding.AwayFromZero)`: scale, round half away, scale back.
    static func roundAway(_ value: Double, digits: Int = 0) -> Double {
        guard digits > 0 else { return value.rounded(.toNearestOrAwayFromZero) }
        let power = pow(10.0, Double(digits))
        return (value * power).rounded(.toNearestOrAwayFromZero) / power
    }
}
