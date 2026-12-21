import Foundation

/// Short model names for the ring note and the recent-turn list (Windows TurnStatistics.cs:504-527 ModelNames).
public enum ModelNames {
    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5", "gpt-6-astra" → "6 Astra",
    /// "claude-fable-5-1[1m]+" → "Fable 5.1+". A trailing "+" (more than one model in the turn) stays; nil for an
    /// empty id.
    public static func short(_ id: String?) -> String? {
        guard let id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let several = id.hasSuffix("+")
        var name = id
        while name.hasSuffix("+") { name.removeLast() }
        // Cut at "[" unless it is the first character (C# IndexOf > 0).
        if let bracket = name.firstIndex(of: "["), bracket > name.startIndex {
            name = String(name[..<bracket])
        }
        for prefix in ["claude-", "gpt-"] where name.lowercased().hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
            break
        }
        let parts = name.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
            .filter { !($0.utf16.count == 8 && allDigits($0)) }
        var text = ""
        for (index, part) in parts.enumerated() {
            let number = allDigits(part)
            if index > 0 { text += number && allDigits(parts[index - 1]) ? "." : " " }
            text += number ? part : upperFirst(part)
        }
        return text.isEmpty ? nil : text + (several ? "+" : "")
    }

    /// .NET char.IsDigit: every character a Unicode decimal digit (Nd).
    private static func allDigits(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.properties.generalCategory == .decimalNumber }
    }

    /// .NET char.ToUpperInvariant on the first character: a one-to-one mapping only ("ß" stays "ß").
    private static func upperFirst(_ text: String) -> String {
        guard let first = text.unicodeScalars.first else { return text }
        let upper = first.properties.uppercaseMapping
        let head = upper.unicodeScalars.count == 1 ? upper : String(first)
        return head + String(String.UnicodeScalarView(text.unicodeScalars.dropFirst()))
    }
}
