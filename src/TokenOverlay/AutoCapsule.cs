// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

namespace TokenOverlay;

internal sealed record MeasuredWorkerRow(string[] Lines, string Right, int Height);

internal sealed record CapsuleMeasurements(Size Size, int Primary, int Middle, int Secondary, int Gap, int Padding)
{
    public int Icon { get; init; }
    public int ValueGap { get; init; }
    public int Dot { get; init; }
    // Room left after the icon so a count in the lower-left note fits under the token count; and, from the content's
    // left edge, where both counts end (0 = the note has no count).
    public int Shift { get; init; }
    public int CountRight { get; init; }
    // Two-line capsule: height of the main row text and of the smaller line under it (0 = single line).
    public int MainHeight { get; init; }
    public int LabelHeight { get; init; }
    public int SubHeight { get; init; }
    // Claude's own lines under the main row (1 or 2, each SubHeight tall, LineGap apart).
    public int SubLines { get; init; }
    // The worker's rows under Claude's lines (0 = none).
    public int ExtraHeight { get; init; }
    // Space added between the stacked lines (0 = touching).
    public int LineGap { get; init; }
    // Space above the third line: the line gap plus room for the divider that sets it apart.
    public int ExtraGap { get; init; }
    // Space above the Paseo total block, divider included (0 = none); the block itself is part of ExtraHeight.
    public int TotalGap { get; init; }
    public IReadOnlyList<MeasuredWorkerRow> WorkerRows { get; init; } = [];
    public IReadOnlyList<MeasuredWorkerRow> TotalRows { get; init; } = [];
}

// Measure and paint with identical pixel fonts and GDI flags, independent of the current monitor DC.
internal static class AutoCapsule
{
    internal const TextFormatFlags Flags = TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine;
    // The cache bar is sized for its longest text so the capsule does not change width as the minutes count down.
    internal const string CacheBarSample = "캐시 60분 남음";
    internal static int CacheBarWidth(Font label, int height) => Width(CacheBarSample, label) + height;
    // Extra space between the capsule's stacked lines, as a share of a line's height.
    internal static int LineGapPercent = 15;
    // Smaller label text ("소모", "TPS", "모델") sits on the bold number's baseline instead of being centred on its own.
    internal static bool BaselineAlign = true;
    // How far down label text moves so its baseline meets the value's, when both are centred in the same line box.
    // Measured on the pixels the way the capsule draws ("H" has no descender or overshoot), so no rounding of font
    // metrics can leave the label a pixel off.
    internal static int BaselineShift(Font label, Font value)
    {
        if (!BaselineAlign) return 0;
        var key = (label.Name, label.Size, value.Name, value.Size);
        if (_shift is { } known && known.Key == key) return known.Shift;
        var box = TextRenderer.MeasureText("가Ag", value, Size.Empty, Flags).Height;
        int Bottom(Font font)
        {
            using var bitmap = new Bitmap(box * 2, box);
            using (var g = Graphics.FromImage(bitmap))
            {
                g.Clear(Color.White);
                TextRenderer.DrawText(g, "H", font, new Rectangle(0, 0, box * 2, box), Color.Black, Color.White, Flags | TextFormatFlags.VerticalCenter);
            }
            for (var y = box - 1; y >= 0; y--)
                for (var x = 0; x < bitmap.Width; x++)
                    if (bitmap.GetPixel(x, y).R < 128) return y;
            return 0;
        }
        var shift = Bottom(value) - Bottom(label);
        _shift = (key, shift);
        return shift;
    }
    private static ((string, float, string, float) Key, int Shift)? _shift;
    // Room for the divider above the third line (another worker's line, set apart from Claude's own two).
    internal static int DividerSpace(int textHeight) => Math.Max(3, textHeight / 4);
    private static (string, string, string, string, string, string?, uint, int, HostApp, bool, bool, string?)? _lastKey;
    private static CapsuleMeasurements? _last;

    public static Font LabelFont(uint dpi, int scale) => PixelFont("Segoe UI", 10, dpi, scale);
    public static Font ValueFont(uint dpi, int scale) => PixelFont("Segoe UI Semibold", 12, dpi, scale);
    // Percentage inside the context ring.
    public static Font RingFont(uint dpi, int scale) => PixelFont("Segoe UI Semibold", (float)(8 * RingLines / 2), dpi, scale);
    // Ring height in capsule lines; the percentage grows with it.
    internal const double RingLines = 2.8;
    // The ring is as tall as the capsule's two lines; the module's disc adds a margin around it.
    internal static (int Disc, int Margin) RingSize(uint dpi, int scale)
    {
        using var value = ValueFont(dpi, scale);
        var line = TextRenderer.MeasureText("가Ag", value, Size.Empty, Flags).Height;
        var margin = Math.Max(2, line / 10);
        return ((int)Math.Round(RingLines * line) + 2 * margin, margin);
    }
    // The widest share a meter shows inside its bar: the bar is never narrower than it. A wider number (the commit's GB
    // to one decimal, "147.2") is drawn in a smaller type to fit (TokenStripForm.DrawMeter).
    internal const string MeterNumberSample = "100";
    // Meter bars have Task Manager's tray icon's proportions, 7 wide to 8 tall.
    internal const double MeterAspect = 7 / 8.0;
    // Meter row vertical padding and caption typography (Draft A parity with macOS MeterRow).
    internal const int MeterBarTopPaddingDip = 7;
    internal const int MeterCaptionGapDip = 3;
    internal const int MeterCaptionBottomPaddingDip = 6;
    internal const int MeterMinLeftDip = 6;
    internal const float MeterCaptionFontPoints = 8f;
    internal static int MeterBarGap(int margin, uint dpi, int scale) =>
        margin + Math.Max(1, OverlayLayoutCalculator.ScaleOverlayDip(1, dpi, scale));
    internal static int MeterRightMargin(int margin, int note, int ring, uint dpi, int scale) =>
        ring == 0 && note == 0
            ? Math.Max(OverlayLayoutCalculator.ScaleOverlayDip(MeterMinLeftDip, dpi, scale), 2 * margin)
            : 2 * margin;
    internal static int MeterRowHeight(int disc, int margin, uint dpi, int scale, int baseGap)
    {
        using var font = MeterCaptionFont(dpi, scale);
        var captionHeight = TextRenderer.MeasureText("32GB", font, Size.Empty, Flags).Height;
        var top = OverlayLayoutCalculator.ScaleOverlayDip(MeterBarTopPaddingDip, dpi, scale);
        var gap = OverlayLayoutCalculator.ScaleOverlayDip(MeterCaptionGapDip, dpi, scale);
        var bottom = OverlayLayoutCalculator.ScaleOverlayDip(MeterCaptionBottomPaddingDip, dpi, scale);
        var barHeight = disc - 4 * margin;
        return Math.Max(disc + baseGap, top + barHeight + gap + captionHeight + bottom);
    }
    // The meters inside the row (from its top left), CPU, memory and GPU: bars side by side with MeterBarGap between,
    // each as tall as the ring less a margin above and below, placed at MeterBarTopPaddingDip with spec captions under
    // them, the first far enough right to clear the row's rounded corner. `room`: the row's width left of the ring and
    // its lines; where 7 to 8 would not leave room for all three (96 DPI, 2026-11-07), the bars narrow to fit, never
    // below the widest number.
    internal static Rectangle[] MeterBars(int disc, int margin, int radius, uint dpi, int scale, int room)
    {
        using var font = MeterFont(dpi, scale);
        var number = TextRenderer.MeasureText(MeterNumberSample, font, Size.Empty, Flags).Width;
        var top = OverlayLayoutCalculator.ScaleOverlayDip(MeterBarTopPaddingDip, dpi, scale);
        var height = disc - 4 * margin;
        var gap = MeterBarGap(margin, dpi, scale);
        var clear = top >= radius ? 0 : (int)Math.Ceiling(radius - Math.Sqrt(radius * radius - (radius - top) * (radius - top)));
        var left = Math.Max(OverlayLayoutCalculator.ScaleOverlayDip(MeterMinLeftDip, dpi, scale), Math.Max(2 * margin, clear + margin));
        var fits = (room - left - 2 * margin - 2 * gap) / 3;
        var width = Math.Max(number + 2 * margin, Math.Min(fits, (int)Math.Round(height * MeterAspect)));
        return Enumerable.Range(0, 3).Select(i => new Rectangle(left + i * (width + gap), top, width, height)).ToArray();
    }
    // The share inside a meter's bar.
    public static Font MeterFont(uint dpi, int scale) => PixelFont("Segoe UI Semibold", 11, dpi, scale);
    // Spec caption centred under a meter's bar.
    public static Font MeterCaptionFont(uint dpi, int scale) => PixelFont("Segoe UI Semibold", MeterCaptionFontPoints, dpi, scale);
    // The CPU lines over the meters: two lines of small text, with a little room under them for the divider.
    // 10 points, as the labels: 8 and then 9 were asked bigger on 2026-11-09.
    public static Font TopLineFont(uint dpi, int scale) => PixelFont("Segoe UI", 10, dpi, scale);
    // Two lines since 2026-11-15 (the busiest group and the next, the user's ask).
    internal static int TopLineHeight(uint dpi, int scale)
    {
        using var font = TopLineFont(dpi, scale);
        return TokenStripForm.TopRowCount * TextRenderer.MeasureText("CPU 1위 가Ag", font, Size.Empty, Flags).Height
            + 3 * Math.Max(2, RingSize(dpi, scale).Margin);
    }
    // The width the ring's lines take in the ring module: the widest line with a margin each side, or nothing.
    internal static int RingNoteWidth(uint dpi, int scale, string? note) =>
        string.IsNullOrWhiteSpace(note) ? 0 : RingNoteWidth(dpi, scale, note.Split('\n'));
    internal static int RingNoteWidth(uint dpi, int scale, string[] lines)
    {
        using var font = LabelFont(dpi, scale);
        return lines.Max(text => TextRenderer.MeasureText(text, font, Size.Empty, Flags).Width) + 4 * RingSize(dpi, scale).Margin;
    }
    // The ring's lines with the first (the model's name) broken in two at the space that leaves the longer part shortest
    // (2026-11-15: "Deepseek V4.1 Flash" left no room for the third meter, the user: "잘린다 막대그래프가"). Null without
    // a space, or when one more line would not stand in the ring's height.
    internal static string[]? RingNoteBroken(uint dpi, int scale, string? note)
    {
        if (string.IsNullOrWhiteSpace(note)) return null;
        var lines = note.Split('\n');
        using var font = LabelFont(dpi, scale);
        var height = TextRenderer.MeasureText("가Ag", font, Size.Empty, Flags).Height;
        if ((lines.Length + 1) * height > RingSize(dpi, scale).Disc) return null;
        var first = lines[0];
        string[]? best = null;
        var narrowest = int.MaxValue;
        for (var i = first.IndexOf(' '); i > 0; i = first.IndexOf(' ', i + 1))
        {
            string[] broken = [first[..i], first[(i + 1)..], .. lines[1..]];
            var width = broken.Max(text => TextRenderer.MeasureText(text, font, Size.Empty, Flags).Width);
            if (width < narrowest) (best, narrowest) = (broken, width);
        }
        return best;
    }
    // Comfortable base width (DIP) beyond which a long worker/sub-agent model name wraps onto two lines instead of
    // stretching the capsule horizontally.
    internal const int WorkerWrapComfortableWidthDip = 300;

    internal static string[]? SplitTwoLines(string text, Func<string, int> measure, Func<string[], bool>? fits = null)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var trimmed = text.Trim();
        var elements = System.Globalization.StringInfo.ParseCombiningCharacters(trimmed);
        if (elements.Length < 2) return null;
        var full = measure(trimmed);

        string[]? fallback = null;
        var fallbackMax = int.MaxValue;

        string[]? TryTier(IEnumerable<(string Left, string Right)> candidates)
        {
            string[]? best = null;
            var bestMax = int.MaxValue;
            var bestLeft = -1;
            foreach (var (left, right) in candidates)
            {
                if (left.Length == 0 || right.Length == 0) continue;
                var lw = measure(left);
                var rw = measure(right);
                var max = Math.Max(lw, rw);
                if (max < bestMax || (max == bestMax && lw > bestLeft))
                {
                    best = [left, right];
                    bestMax = max;
                    bestLeft = lw;
                }
            }
            if (best is null || bestMax >= full) return null;
            if (fits is null || fits(best)) return best;
            if (bestMax < fallbackMax)
            {
                fallback = best;
                fallbackMax = bestMax;
            }
            return null;
        }

        // Priority 1: space boundaries separating non-empty trimmed left and right substrings.
        IEnumerable<(string Left, string Right)> SpaceSplits()
        {
            for (var i = 0; i < trimmed.Length; i++)
                if (char.IsWhiteSpace(trimmed[i]))
                    yield return (trimmed[..i].Trim(), trimmed[(i + 1)..].Trim());
        }
        if (TryTier(SpaceSplits()) is { } spaceHit) return spaceHit;

        // Priority 2: '-', '/', '_' boundaries, keeping the separator at the end of line 1.
        IEnumerable<(string Left, string Right)> SeparatorSplits()
        {
            for (var i = 0; i < trimmed.Length - 1; i++)
                if (trimmed[i] is '-' or '/' or '_')
                    yield return (trimmed[..(i + 1)], trimmed[(i + 1)..]);
        }
        if (TryTier(SeparatorSplits()) is { } sepHit) return sepHit;

        // Priority 3: grapheme-cluster boundary fallback (never splits UTF-16 surrogate pairs or combining marks).
        IEnumerable<(string Left, string Right)> CharSplits()
        {
            for (var k = 1; k < elements.Length; k++)
            {
                var i = elements[k];
                yield return (trimmed[..i], trimmed[i..]);
            }
        }
        return TryTier(CharSplits()) ?? fallback;
    }

    internal static (MeasuredWorkerRow Row, int Width) LayoutWorkerRow(
        string left,
        string right,
        int wrapLimit,
        int singleWidth,
        Func<string[], int> wrappedWidth,
        int subHeight,
        int labelHeight,
        Func<string, int> measureLabel)
    {
        if (left.Length > 0 && singleWidth > wrapLimit
            && SplitTwoLines(left, measureLabel, lines => wrappedWidth(lines) <= wrapLimit) is { } broken)
        {
            var rowHeight = Math.Max(subHeight, 2 * labelHeight);
            var needed = Math.Min(wrappedWidth(broken), wrapLimit);
            return (new MeasuredWorkerRow(broken, right, rowHeight), needed);
        }
        return (new MeasuredWorkerRow(left.Length > 0 ? [left] : [], right, subHeight), singleWidth);
    }

    // The worker's rows under its name: a provider at the left ("" when none) beside a rate or cache line at the
    // right ("" when none), as many rows as the longer list.
    internal static (string Left, string Right)[] WorkerRows(OverlayPresentation p)
    {
        var right = new[] { p.WorkerSubLine, p.WorkerThirdLine, p.WorkerCacheLine }.Where(l => !string.IsNullOrEmpty(l)).ToArray();
        var left = string.IsNullOrEmpty(p.WorkerProvider) ? [] : p.WorkerProvider.Split('\n');
        return Enumerable.Range(0, Math.Max(left.Length, right.Length))
            .Select(i => (left.ElementAtOrDefault(i) ?? "", right.ElementAtOrDefault(i) ?? "")).ToArray();
    }

    // The Paseo total block's rows: a model at the left beside its agents and tokens at the right.
    internal static (string Left, string Right)[] TotalRows(OverlayPresentation p)
    {
        var left = string.IsNullOrEmpty(p.TotalModels) ? [] : p.TotalModels.Split('\n');
        var right = string.IsNullOrEmpty(p.TotalRates) ? [] : p.TotalRates.Split('\n');
        return Enumerable.Range(0, Math.Max(left.Length, right.Length))
            .Select(i => (left.ElementAtOrDefault(i) ?? "", right.ElementAtOrDefault(i) ?? "")).ToArray();
    }

    // "모델 71.50 TPS" → label, value, unit: drawn like the metrics above (label font + bold value font).
    // Split from the end, so a label of several words ("DeepSeek V4.1 Flash 247 TPS") keeps "TPS" last, in its column.
    internal static (string Label, string Value, string Unit) SplitSubLine(string line)
    {
        var parts = line.Split(' ');
        return parts.Length switch
        {
            1 => (parts[0], "", ""),
            2 => (parts[0], parts[1], ""),
            _ => (string.Join(' ', parts[..^2]), parts[^2], parts[^1])
        };
    }

    // "캐시 만료 109.0k" → ("캐시 만료", "109.0k"): a note that ends in a token count, drawn in the token column.
    internal static (string Label, string Count)? SplitNoteCount(string? note)
    {
        var space = note?.LastIndexOf(' ') ?? -1;
        if (space <= 0) return null;
        var count = note![(space + 1)..];
        return System.Text.RegularExpressions.Regex.IsMatch(count, @"^\d+(\.\d+)?[kM]?$") ? (note[..space], count) : null;
    }

    // "캐시히트 99.1%" → ("캐시히트", "99.1%"): a note that ends in a share, drawn at the lower left like "소모 4.72M".
    internal static (string Label, string Value)? SplitNotePercent(string? note)
    {
        var space = note?.LastIndexOf(' ') ?? -1;
        if (space <= 0) return null;
        var share = note![(space + 1)..];
        return System.Text.RegularExpressions.Regex.IsMatch(share, @"^\d+(\.\d+)?%$") ? (note[..space], share) : null;
    }

    internal static int SubLineWidth(string line, Font label, Font value, int gap)
    {
        var (prefix, number, unit) = SplitSubLine(line);
        return Width(prefix, label) + (number.Length > 0 ? gap + Width(number, value) : 0)
            + (unit.Length > 0 ? gap + Width(unit, label) : 0) + 2;
    }
    private static Font PixelFont(string family, float points, uint dpi, int scale) =>
        new(family, points * (dpi == 0 ? 96 : dpi) / 72f * scale / 100f, FontStyle.Regular, GraphicsUnit.Pixel);
    internal static int Width(string text, Font font) => TextRenderer.MeasureText(text, font, Size.Empty, Flags).Width;

    // "⚡ TPS" → ("⚡", "TPS") when the unit trails the value; otherwise the whole label leads.
    internal static (string Prefix, string Unit) SplitLabel(OverlayMetric metric)
    {
        if (!metric.LabelAfterValue) return (metric.CompactLabel, "");
        var space = metric.CompactLabel.LastIndexOf(' ');
        return space < 0 ? ("", metric.CompactLabel) : (metric.CompactLabel[..space], metric.CompactLabel[(space + 1)..]);
    }

    // Space between the icon, the token count, the seconds and the speed (two thirds of the earlier 2 x MetricGap).
    internal static int ItemGap(OverlayRenderMetrics m) => Math.Max(5, m.MetricGap * 4 / 3);
    // Between the three numbers themselves: narrower, so "1분 2초" (which has its own space) still reads as one item.
    internal static int ValueGap(OverlayRenderMetrics m) => Math.Max(4, m.MetricGap);

    internal static int IconSize(Font valueFont) =>
        TextRenderer.MeasureText("가Ag", valueFont, Size.Empty, Flags).Height * 9 / 10;

    public static CapsuleMeasurements Measure(OverlayPresentation p, uint dpi, int scale)
    {
        var key = (p.Primary.CompactLabel, p.Primary.Value, p.CompactMiddle?.Value ?? "",
            p.Secondary.CompactLabel, p.Secondary.Value, p.StatusText, dpi, scale,
            p.App, p.Running, p.Secondary.LabelAfterValue, p.SubLine + "\u0001" + p.SubLine2 + "\u0001" + p.SubLineLeft + (p.SubLineLeftBar is null ? "" : "\u0001bar") + "\u0001" + p.WorkerLine + "\u0001" + p.WorkerSubLine + "\u0001" + p.WorkerThirdLine + "\u0001" + p.WorkerCacheLine + "\u0001" + p.WorkerProvider + "\u0001" + p.TotalLine + "\u0001" + p.TotalModels + "\u0001" + p.TotalRates + "\u0001" + LineGapPercent);
        if (_lastKey == key && _last is not null) return _last;
        using var label = LabelFont(dpi, scale);
        using var value = ValueFont(dpi, scale);
        var m = OverlayRenderMetrics.Create(dpi, scale);
        int Metric(OverlayMetric metric)
        {
            var (prefix, unit) = SplitLabel(metric);
            var total = Width(metric.Value, value) + 2;
            if (prefix.Length > 0) total += Width(prefix, label) + m.CompactMetricGap;
            if (unit.Length > 0) total += Width(unit, label) + m.CompactMetricGap;
            return total;
        }
        var primary = Metric(p.Primary);
        var middle = Width(p.CompactMiddle?.Value ?? "", value) + 2;
        var secondary = Metric(p.Secondary);
        var gap = ItemGap(m);
        var textHeight = TextRenderer.MeasureText("가Ag", value, Size.Empty, Flags).Height;
        var labelHeight = TextRenderer.MeasureText("가Ag", label, Size.Empty, Flags).Height;
        var icon = p.App == HostApp.None ? 0 : IconSize(value);
        var dot = p.Running ? Math.Max(4, textHeight / 3) : 0;
        var lead = (icon > 0 ? icon + gap : 0) + (dot > 0 ? dot + m.CompactMetricGap : 0);
        var noteCount = string.IsNullOrEmpty(p.SubLine) || p.SubLineLeftBar is not null ? null : SplitNoteCount(p.SubLineLeft);
        // The note's label and count must fit left of where the token count ends; if not, the top row moves right.
        var shift = noteCount is var (noteLabel, count)
            ? Math.Max(0, Width(noteLabel, label) + m.CompactMetricGap + Width(count, value) + 2 - lead - primary) : 0;
        var width = primary + middle + secondary + 2 * ValueGap(m) + 2 * m.HorizontalPadding + lead + shift;
        if (!string.IsNullOrWhiteSpace(p.StatusText))
            width = Width(p.StatusText, label) + 2 * m.HorizontalPadding + 2 + (icon > 0 ? icon + gap : 0);
        var height = Math.Max(OverlayLayoutCalculator.GetCollapsedSize(dpi, scale, CollapsedDisplayMode.TwoFields).Height,
            TextRenderer.MeasureText("가Ag", value, Size.Empty, Flags).Height + 2 * m.MetricGap);
        var subHeight = 0;
        var subLines = 0;
        var lineGap = (int)Math.Round(textHeight * LineGapPercent / 100.0);
        if (!string.IsNullOrEmpty(p.SubLine) && string.IsNullOrWhiteSpace(p.StatusText))
        {
            subLines = string.IsNullOrEmpty(p.SubLine2) ? 1 : 2;
            subHeight = textHeight;
            // The cache note sits at the lower left, on the lowest rate line.
            var share = noteCount is null && p.SubLineLeftBar is null ? SplitNotePercent(p.SubLineLeft) : null;
            var left = string.IsNullOrEmpty(p.SubLineLeft) ? 0
                : share is var (shareLabel, shareValue) ? Width(shareLabel, label) + m.CompactMetricGap + Width(shareValue, value) + 2 + gap
                : (noteCount is not null ? lead + shift + primary
                    : p.SubLineLeftBar is null ? Width(p.SubLineLeft, label) : CacheBarWidth(label, subHeight)) + gap;
            width = Math.Max(width, (subLines == 1 ? left : 0) + SubLineWidth(p.SubLine, label, value, m.CompactMetricGap) + 2 * m.HorizontalPadding);
            height = Math.Max(height, textHeight + subHeight + m.MetricGap + m.MetricGap / 2) + lineGap;
            if (subLines == 2)
            {
                width = Math.Max(width, left + SubLineWidth(p.SubLine2!, label, value, m.CompactMetricGap) + 2 * m.HorizontalPadding);
                height += subHeight + lineGap;
            }
        }
        var extraHeight = 0;
        var totalGap = 0;
        var measuredWorkers = Array.Empty<MeasuredWorkerRow>();
        var measuredTotals = Array.Empty<MeasuredWorkerRow>();
        if (subHeight > 0 && !string.IsNullOrEmpty(p.WorkerLine))
        {
            // Incorporate both worker and total header widths first so wrapLimit knows the full base width.
            width = Math.Max(width, SubLineWidth(p.WorkerLine, label, value, m.CompactMetricGap) + gap + 2 * m.HorizontalPadding);
            if (!string.IsNullOrEmpty(p.TotalLine))
                width = Math.Max(width, SubLineWidth(p.TotalLine, label, value, m.CompactMetricGap) + gap + 2 * m.HorizontalPadding);
            var wrapLimit = Math.Max(width, OverlayLayoutCalculator.ScaleOverlayDip(WorkerWrapComfortableWidthDip, dpi, scale));
            int MeasureLabel(string text) => Width(text, label);
            // A row is drawn leaving a part gap (and a pixel per part) before where it begins.
            MeasuredWorkerRow[] MeasureRows((string Left, string Right)[] block)
            {
                var result = new MeasuredWorkerRow[block.Length];
                for (var i = 0; i < block.Length; i++)
                {
                    var (left, right) = block[i];
                    var singleWidth = (left.Length > 0 ? Width(left, label) + gap : 0)
                        + (right.Length > 0 ? SubLineWidth(right, label, value, m.CompactMetricGap) + (left.Length > 0 ? m.CompactMetricGap + 2 : 0) : 0)
                        + 2 * m.HorizontalPadding;
                    int WrappedWidth(string[] lines) =>
                        (lines.Length > 0 ? lines.Max(l => Width(l, label)) + gap : 0)
                        + (right.Length > 0 ? SubLineWidth(right, label, value, m.CompactMetricGap) + (lines.Length > 0 ? m.CompactMetricGap + 2 : 0) : 0)
                        + 2 * m.HorizontalPadding;
                    var (row, needed) = LayoutWorkerRow(left, right, wrapLimit, singleWidth, WrappedWidth, subHeight, labelHeight, MeasureLabel);
                    width = Math.Max(width, needed);
                    result[i] = row;
                }
                return result;
            }
            // The worker's name at the left with its rate at the right, then its 모델, 생성 and cache hit lines at the
            // right and its providers at the left, one per row, as many rows as the longer of the two.
            measuredWorkers = MeasureRows(WorkerRows(p));
            extraHeight = subHeight + measuredWorkers.Sum(r => lineGap + r.Height);
            // The Paseo total block under its own divider, laid out like the block above it.
            if (!string.IsNullOrEmpty(p.TotalLine))
            {
                measuredTotals = MeasureRows(TotalRows(p));
                totalGap = lineGap + DividerSpace(textHeight);
                extraHeight += totalGap + subHeight + measuredTotals.Sum(r => lineGap + r.Height);
            }
            height += extraHeight + lineGap + DividerSpace(textHeight);
        }
        _lastKey = key;
        return _last = new(new Size(width, height), primary, middle, secondary, gap, m.HorizontalPadding)
            { ValueGap = ValueGap(m), Icon = icon, Dot = dot, Shift = shift, CountRight = noteCount is null ? 0 : lead + shift + primary, MainHeight = textHeight, LabelHeight = labelHeight, SubHeight = subHeight, SubLines = subLines, ExtraHeight = extraHeight, LineGap = subHeight > 0 ? lineGap : 0, ExtraGap = extraHeight > 0 ? lineGap + DividerSpace(textHeight) : 0, TotalGap = totalGap, WorkerRows = measuredWorkers, TotalRows = measuredTotals };
    }
}
