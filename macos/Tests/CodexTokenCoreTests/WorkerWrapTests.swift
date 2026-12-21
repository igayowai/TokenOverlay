import CoreGraphics
import Testing
@testable import CodexTokenCore

@Suite struct WorkerWrapChecks {
    /// Simple deterministic width measure (7 pt per ASCII char, 13 pt per wide/CJK char).
    private func measure(_ text: String) -> CGFloat {
        text.reduce(0) { sum, ch in
            sum + (ch.isASCII ? 7 : 13)
        }
    }

    private func layout(
        _ label: String,
        rate: String = "×2 1916만 토큰",
        wrapLimit: CGFloat = WorkerWrap.comfortableWidth,
        rateWidth: CGFloat = 110,
        subHeight: CGFloat = 20,
        labelHeight: CGFloat = 16
    ) -> (row: WorkerWrap.MeasuredRow, width: CGFloat) {
        let row = WorkerLine(label: label, rate: rate)
        let padding: CGFloat = 20
        let gap: CGFloat = 10
        let extra: CGFloat = rate.isEmpty ? 0 : rateWidth + (label.isEmpty ? 0 : 6)
        let singleWidth = (label.isEmpty ? 0 : measure(label) + gap) + extra + padding
        return WorkerWrap.layoutRow(
            row,
            wrapLimit: wrapLimit,
            singleWidth: singleWidth,
            wrappedWidth: { lines in
                let maxLabel = lines.map(measure).max() ?? 0
                return (lines.isEmpty ? 0 : maxLabel + gap) + extra + padding
            },
            subHeight: subHeight,
            labelHeight: labelHeight,
            measureLabel: measure
        )
    }

    @Test func shortAndNormalNamesStayOneLine() {
        for name in ["Deepseek V4.1 Flash", "GPT 6.3 Astra", "그 외 4종"] {
            let result = layout(name)
            #expect(result.row.lines == [name])
            #expect(result.row.height == 20)
            #expect(result.width <= WorkerWrap.comfortableWidth)
        }
    }

    @Test func longSpaceSeparatedNameSplitsCleanly() {
        let name = "Deepseek V4.1 Flash 1017 Uncensored"
        let result = layout(name)
        #expect(result.row.lines == ["Deepseek V4.1 Flash", "1017 Uncensored"])
        #expect(result.row.height == 32)
        #expect(result.width <= WorkerWrap.comfortableWidth)
    }

    @Test func spaceSplitPrefersTopHeavyOnTie() {
        let broken = WorkerWrap.splitTwoLines("AA B CC") { CGFloat($0.count) * 10 }
        #expect(broken == ["AA B", "CC"])
    }

    @Test func hyphenAndSlashSeparatedNamesSplitAfterSeparator() {
        let hyphen = WorkerWrap.splitTwoLines("deepseek-v4.1-flash-1214-uncensored", measure: measure)
        #expect(hyphen == ["deepseek-v4.1-flash-", "1214-uncensored"])

        let slash = WorkerWrap.splitTwoLines("silkcompute/deepseek-v4.1-flash-1214", measure: measure)
        #expect(slash == ["silkcompute/deepseek-", "v4.1-flash-1214"])

        let onlySlash = WorkerWrap.splitTwoLines("silkcompute/deepseekv41flash", measure: measure)
        #expect(onlySlash == ["silkcompute/", "deepseekv41flash"])

        let underscore = WorkerWrap.splitTwoLines("deepseek_v41_flash_uncensored", measure: measure)
        #expect(underscore == ["deepseek_v41_", "flash_uncensored"])
    }

    @Test func unbrokenIdentifierSplitsByCharacterCount() {
        let broken = WorkerWrap.splitTwoLines("DeepseekV41Flash1017Uncensored", measure: { CGFloat($0.count) * 7 })
        #expect(broken == ["DeepseekV41Flas", "h1017Uncensored"])

        let odd = WorkerWrap.splitTwoLines("ABCDEFGHI", measure: { CGFloat($0.count) * 7 })
        #expect(odd == ["ABCDE", "FGHI"])
    }

    @Test func ultraLongNameClampsWidthAtWrapLimit() {
        let ultraLong = "SuperMegaUltraLongProviderNamespaceModelFamilyVersion1017 UncensoredPreviewEditionExtraLongSuffix"
        let result = layout(ultraLong)
        #expect(result.row.lines.count == 2)
        #expect(result.row.height == 32)
        #expect(result.width == WorkerWrap.comfortableWidth)
    }

    @Test func emptyAndSingleCharLabelsDoNotCrashAndStayOneLine() {
        #expect(WorkerWrap.splitTwoLines("", measure: measure) == nil)
        #expect(WorkerWrap.splitTwoLines("   ", measure: measure) == nil)
        #expect(WorkerWrap.splitTwoLines("A", measure: measure) == nil)
        #expect(WorkerWrap.splitTwoLines(" A ", measure: measure) == nil)

        let emptyRow = layout("", rate: "생성 180.20 TPS")
        #expect(emptyRow.row.lines.isEmpty)
        #expect(emptyRow.row.height == 20)

        let singleChar = layout("A", wrapLimit: 10)
        #expect(singleChar.row.lines == ["A"])
        #expect(singleChar.row.height == 20)
    }

    @Test func rowHeightNeverShrinksBelowSubHeight() {
        let name = "Deepseek V4.1 Flash 1017 Uncensored"
        let result = layout(name, subHeight: 40, labelHeight: 16)
        #expect(result.row.lines == ["Deepseek V4.1 Flash", "1017 Uncensored"])
        #expect(result.row.height == 40)
    }

    @Test func lopsidedSpaceOrSeparatorFallsThroughToFittingSplit() {
        let lopsidedUnderscore = "_" + String(repeating: "B", count: 33)
        let underscoreResult = layout(lopsidedUnderscore)
        #expect(underscoreResult.row.lines == ["_" + String(repeating: "B", count: 16), String(repeating: "B", count: 17)])
        #expect(underscoreResult.width == 265)
        #expect(underscoreResult.width <= WorkerWrap.comfortableWidth)

        let lopsidedSpace = "X " + String(repeating: "B", count: 32)
        let spaceResult = layout(lopsidedSpace)
        #expect(spaceResult.row.lines == ["X " + String(repeating: "B", count: 15), String(repeating: "B", count: 17)])
        #expect(spaceResult.width == 265)
        #expect(spaceResult.width <= WorkerWrap.comfortableWidth)

        let spaceToSep = "X deepseek-v4.1-flash-1214-uncensored"
        let sepResult = layout(spaceToSep)
        #expect(sepResult.row.lines == ["X deepseek-v4.1-", "flash-1214-uncensored"])
        #expect(sepResult.width <= WorkerWrap.comfortableWidth)
    }

    @Test func emojiNeverSplitsMidGrapheme() {
        #expect(WorkerWrap.splitTwoLines("😀", measure: measure) == nil)
        let withEmoji = String(repeating: "A", count: 16) + "😀" + String(repeating: "B", count: 16)
        let broken = WorkerWrap.splitTwoLines(withEmoji, measure: { CGFloat($0.count) * 7 })
        #expect(broken == [String(repeating: "A", count: 16) + "😀", String(repeating: "B", count: 16)])
    }
}
