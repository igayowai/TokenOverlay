import CoreGraphics
import Foundation

/// Automatic two-line wrapping for long sub-agent / worker model names in the macOS capsule.
public enum WorkerWrap {
    /// Unscaled capsule DIP width target: normal names stay on one line while long names wrap onto two.
    public static let comfortableWidth: CGFloat = 300

    public struct MeasuredRow: Equatable, Sendable {
        public var lines: [String]
        public var rate: String
        public var height: CGFloat

        public init(lines: [String], rate: String, height: CGFloat) {
            self.lines = lines
            self.rate = rate
            self.height = height
        }
    }

    /// Splits `text` into two balanced lines minimizing the wider line, preferring a top-heavy split
    /// (`leftWidth >= rightWidth`) on ties. Returns `nil` when no split reduces the single-line width.
    /// When `fits` is supplied, a higher-priority split (spaces, then `-`/`/`/`_`) is accepted immediately
    /// only if it satisfies `fits`; otherwise later priorities are tried and the narrowest split wins.
    public static func splitTwoLines(
        _ text: String,
        fits: ([String]) -> Bool = { _ in true },
        measure: (String) -> CGFloat
    ) -> [String]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        let full = measure(trimmed)

        var fallback: (left: String, right: String, score: CGFloat)?
        func tryTier(_ pairs: [(String, String)]) -> [String]? {
            guard let best = pickBest(from: pairs, measure: measure), best.score < full else { return nil }
            let pair = [best.left, best.right]
            if fits(pair) {
                return pair
            }
            if fallback == nil || best.score < fallback!.score {
                fallback = best
            }
            return nil
        }

        // Priority 1: spaces separating non-empty trimmed substrings.
        var spacePairs: [(String, String)] = []
        for index in trimmed.indices where trimmed[index].isWhitespace {
            let left = String(trimmed[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(trimmed[trimmed.index(after: index)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty, !right.isEmpty {
                spacePairs.append((left, right))
            }
        }
        if let hit = tryTier(spacePairs) { return hit }

        // Priority 2: split after "-", "/", or "_" keeping the separator at the end of line 1.
        let separators: Set<Character> = ["-", "/", "_"]
        var sepPairs: [(String, String)] = []
        for index in trimmed.indices where separators.contains(trimmed[index]) {
            let splitIndex = trimmed.index(after: index)
            guard splitIndex < trimmed.endIndex else { continue }
            let left = String(trimmed[..<splitIndex])
            let right = String(trimmed[splitIndex...])
            if !left.isEmpty, !right.isEmpty {
                sepPairs.append((left, right))
            }
        }
        if let hit = tryTier(sepPairs) { return hit }

        // Priority 3: character boundary split for unbroken identifiers or lopsided space/separator fallback.
        var charPairs: [(String, String)] = []
        var index = trimmed.index(after: trimmed.startIndex)
        while index < trimmed.endIndex {
            charPairs.append((String(trimmed[..<index]), String(trimmed[index...])))
            index = trimmed.index(after: index)
        }
        if let hit = tryTier(charPairs) { return hit }

        return fallback.map { [$0.left, $0.right] }
    }

    /// Measures one worker/total row, wrapping its label onto two lines when `singleWidth > wrapLimit`.
    public static func layoutRow(
        _ row: WorkerLine,
        wrapLimit: CGFloat,
        singleWidth: CGFloat,
        wrappedWidth: ([String]) -> CGFloat,
        subHeight: CGFloat,
        labelHeight: CGFloat,
        measureLabel: (String) -> CGFloat
    ) -> (row: MeasuredRow, width: CGFloat) {
        if !row.label.isEmpty,
           singleWidth > wrapLimit,
           let broken = splitTwoLines(row.label, fits: { wrappedWidth($0) <= wrapLimit }, measure: measureLabel) {
            let rowHeight = max(subHeight, 2 * labelHeight)
            let needed = min(wrappedWidth(broken), wrapLimit)
            return (MeasuredRow(lines: broken, rate: row.rate, height: rowHeight), needed)
        }
        return (MeasuredRow(lines: row.label.isEmpty ? [] : [row.label], rate: row.rate, height: subHeight), singleWidth)
    }

    private static func pickBest(
        from pairs: [(String, String)],
        measure: (String) -> CGFloat
    ) -> (left: String, right: String, score: CGFloat)? {
        var best: (left: String, right: String, leftWidth: CGFloat, score: CGFloat, topHeavy: Bool)?
        for (left, right) in pairs {
            let lw = measure(left)
            let rw = measure(right)
            let score = max(lw, rw)
            let topHeavy = lw >= rw
            if let current = best {
                let better: Bool
                if score != current.score {
                    better = score < current.score
                } else if topHeavy != current.topHeavy {
                    better = topHeavy
                } else {
                    better = lw > current.leftWidth
                }
                if !better { continue }
            }
            best = (left, right, lw, score, topHeavy)
        }
        return best.map { ($0.left, $0.right, $0.score) }
    }
}
