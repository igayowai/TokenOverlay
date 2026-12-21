import Foundation

/// One number on the capsule's main row (Windows OverlayMetric).
public struct CapsuleMetric: Equatable, Sendable {
    /// Word on the capsule: "소모"/"직전" before the value, "TPS"/"⚡ TPS"/"⚡⚡ TPS"/"⚡* TPS" after it, "" for the time.
    public var label: String
    /// Word in the details panel ("소모 토큰", "출력 토큰/초", "소요 시간").
    public var expandedLabel: String
    public var value: String
    public var hasValue: Bool
    /// The label's last word follows the value ("22.06 TPS"); its other words lead it ("⚡").
    public var labelAfterValue: Bool
    /// The value is drawn in the accent colour (the TPS rate, Windows DisplayField.ContextPercent slot).
    public var accent: Bool

    public init(label: String, expandedLabel: String, value: String, labelAfterValue: Bool = false, accent: Bool = false) {
        self.label = label; self.expandedLabel = expandedLabel; self.value = value
        self.hasValue = value != OverlayFormat.noValue
        self.labelAfterValue = labelAfterValue; self.accent = accent
    }

    /// Text drawn left of the value and right of it (AutoCapsule.SplitLabel): ("소모", ""), ("⚡⚡", "TPS"), ("", "TPS").
    public var split: (prefix: String, unit: String) {
        guard labelAfterValue else { return (label, "") }
        guard let space = label.lastIndex(of: " ") else { return ("", label) }
        return (String(label[..<space]), String(label[label.index(after: space)...]))
    }
}

/// One row of the details panel. An empty label means the value is a centred note in the label colour.
public struct DetailRow: Equatable, Sendable {
    public var label: String
    public var value: String
    public var hasValue: Bool { value != OverlayFormat.noValue }
    public init(label: String, value: String) { self.label = label; self.value = value }
}

/// A rate line split for drawing (AutoCapsule.SplitSubLine): label (label font), value (bold), unit (label font).
/// Split from the end, so a label of several words keeps the unit last.
public struct SubLineParts: Equatable, Sendable {
    public var label: String
    public var value: String
    public var unit: String

    public init(label: String, value: String, unit: String) {
        self.label = label; self.value = value; self.unit = unit
    }

    public init(_ line: String) {
        let parts = line.components(separatedBy: " ")
        switch parts.count {
        case 1: (label, value, unit) = (parts[0], "", "")
        case 2: (label, value, unit) = (parts[0], parts[1], "")
        default: (label, value, unit) = (parts.dropLast(2).joined(separator: " "), parts[parts.count - 2], parts[parts.count - 1])
        }
    }

    /// "생성 —": the dash stays in the numbers' column and the unit's place ("TPS" wide) is left empty, so it lines up
    /// with the rates above it (Drawing.cs:212).
    public var reservesUnitSlot: Bool { unit.isEmpty && value == OverlayFormat.noValue }

    /// "캐시 만료 109.0k" → ("캐시 만료", "109.0k"): a note ending in a token count, drawn right-aligned under the
    /// capsule's token count in the value font (AutoCapsule.SplitNoteCount).
    public static func noteCount(_ note: String?) -> (label: String, count: String)? {
        splitLast(note, pattern: #"^\d+(\.\d+)?[kM]?$"#).map { ($0.0, $0.1) }
    }

    /// "캐시히트 99.1%" → ("캐시히트", "99.1%"): a note ending in a share, drawn as label + bold value
    /// (AutoCapsule.SplitNotePercent).
    public static func notePercent(_ note: String?) -> (label: String, value: String)? {
        splitLast(note, pattern: #"^\d+(\.\d+)?%$"#).map { ($0.0, $0.1) }
    }

    private static func splitLast(_ note: String?, pattern: String) -> (String, String)? {
        guard let note, let space = note.lastIndex(of: " "), space > note.startIndex else { return nil }
        let tail = String(note[note.index(after: space)...])
        guard tail.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return (String(note[..<space]), tail)
    }
}

/// Everything the drawer needs for one capsule, its details panel and its recent-turn list
/// (Windows OverlayPresentation as TurnPresentation.Create fills it).
public struct CapsuleLines: Equatable, Sendable {
    public var app: HostApp?
    /// Text that replaces the numbers ("현재 채팅 · 집계 대기", "작업 중 · 완료 후 표시", a waiting state); drawn centred in
    /// the label colour beside the app icon. Nil when the numbers show.
    public var statusText: String?
    /// A newer turn runs; the numbers are the previous finished turn. Draws the accent dot before the numbers.
    public var running: Bool
    public var primary: CapsuleMetric
    /// The turn's time between the two numbers (CompactMiddle); its value is centred.
    public var middle: CapsuleMetric
    public var secondary: CapsuleMetric
    /// "모델 71.50 TPS" / "모델 —"; nil on a status capsule.
    public var subLine: String?
    /// "생성 100.67 TPS" / "생성 —"; nil on a status capsule. The lowest rate line; the cache note sits on it.
    public var subLine2: String?
    /// Lower-left cache note ("캐시 47분 남음", "캐시 만료 101.0k", "캐시히트 99.1%").
    public var subLineLeft: String?
    public var subLineLeftAlert: Bool
    /// When set, the note is drawn inside this bar.
    public var subLineLeftBar: CacheBar?
    public var contextFill: Double?
    public var ringNote: String?
    public var ringNoteAlert: Bool
    public var ringNoteDone: Bool
    /// Outside worker rows (DeepSeek on Claude), passed through as the reader built them.
    public var workers: [WorkerLine]
    /// The details panel's rows (15 at most; 13 for an app without the 생성 rate).
    public var expandedRows: [DetailRow]
    public var history: [HistoryRow]
    public var historyTitle: String
    public var historyHeader: [String]
    public var historyFooter: String?
    /// The meters' row over the capsule (Windows OverlayPresentation.CpuMeter, menu "CPU·램·GPU 표시", off by default):
    /// CPU, memory and GPU bars beside the ring with the CPU lines above them; the row then runs the capsule's width.
    public var cpuMeter: Bool = false
    /// Number of visible CPU top lines above the meter bars (`0...CpuTop.rowCount`).
    public var cpuTopRowCount: Int = 0
    /// The M6 local compute monitor strip under the capsule (Mac only, on by default).
    public var m6Monitor: Bool = false

    /// Footer rows of the list, one per line.
    public var historyFooterLines: [String] { OverlayFormat.footerLines(historyFooter) }
    /// The list has something to show: turns or footer lines (Claude sessions and Go tables are added elsewhere).
    public var hasHistoryPanel: Bool { !history.isEmpty || !historyFooterLines.isEmpty }
    public var subLineParts: SubLineParts? { subLine.map(SubLineParts.init) }
    public var subLine2Parts: SubLineParts? { subLine2.map(SubLineParts.init) }
}

/// Turns a capsule's data into its lines (Windows TurnPresentation, TurnStatistics.cs:529-616).
public enum TurnPresentation {
    /// Note shown while telemetry has not delivered a turn's requests (ModelRate.Waiting).
    public static let telemetryWaiting = "계측 수집 대기"
    /// Waiting states that replace the numbers (OverlayContext): at startup, and while no single chat window is routed.
    public static let startupStatus = "현재 채팅 확인 중…"
    public static let routeWaitingStatus = "현재 채팅 확인 대기"
    /// What a capsule with no numbers says (OverlayContext.Tick): the chat known, "채팅 … 집계 대기…"; not known,
    /// "현재 채팅 확인 대기". Why it is not known goes to the diagnostic log only, as on Windows (route.LastError), so a
    /// long reason ("현재 화면 제목과 일치하는 유일한 로컬 Claude 세션을 확인할 수 없음") never stretches the capsule
    /// (user, 2026-12-05: "가로로 왤캐 길어져").
    public static func waitingStatus(chatID: String?) -> String {
        guard let chatID, !chatID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return routeWaitingStatus }
        return switchingStatus(threadID: chatID)
    }

    /// After the chat on screen changed, until its log is read: "채팅 019a…f3c2d1 집계 대기…".
    public static func switchingStatus(threadID: String?) -> String {
        guard let threadID, !threadID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "채팅 확인 중 집계 대기…" }
        return "채팅 \(OverlayFormat.shortThreadID(threadID)) 집계 대기…"
    }

    /// The recent-turn rows (HistoryRows): "1턴 전", tokens, time, whole-turn rate with the turn's own Fast mark,
    /// model-request rate, cache read share ("↻ " when the cache was rebuilt), model short name.
    public static func historyRows(_ history: TurnHistory?) -> [HistoryRow] {
        guard let history else { return [] }
        return history.turns.enumerated().map { index, turn in
            HistoryRow(
                when: "\(index + 1)턴 전",
                tokens: turn.total.map(OverlayFormat.tokenCount) ?? OverlayFormat.noValue,
                seconds: turn.seconds.map(OverlayFormat.duration) ?? OverlayFormat.noValue,
                rate: turn.tokensPerSecond.map { fastMark(turn.fastMode) + OverlayFormat.rate($0) } ?? OverlayFormat.noValue,
                model: turn.modelTokensPerSecond.map(OverlayFormat.rate) ?? OverlayFormat.noValue,
                modelName: ModelNames.short(turn.model) ?? OverlayFormat.noValue,
                cache: (turn.restored ? "↻ " : "") + (CacheStatusText.percent(cached: turn.cached, input: turn.input) ?? OverlayFormat.noValue))
        }
    }

    /// Use the same completed rows as the Ctrl list. The running first turn has no previous turn.
    public static func openCodeMenuTurns(_ lines: CapsuleLines) -> [String] {
        guard !lines.history.isEmpty else { return [lines.statusText ?? "완료된 턴 없음"] }
        return lines.history.enumerated().map { index, row in
            let label = index == 0 ? "직전 턴" : row.when
            return "\(label)  \(row.tokens) 토큰 · \(row.seconds) · \(row.rate) TPS"
        }
    }

    /// The capsule's lines. `ringEnabled` is the "컨텍스트 원 표시" setting: off drops the ring and its note.
    /// The rate lines cannot be switched off (Windows ChooseLines keeps them); the worker's cache and provider lines,
    /// which ChooseLines may drop, come in `CapsuleData.workers` as the reader built them.
    /// `data.status` set: a waiting capsule (that text, the app icon, the list footer, nothing else).
    public static func create(_ data: CapsuleData?, ringEnabled: Bool = true) -> CapsuleLines {
        var lines = data?.status.map { waiting($0, data: data!) } ?? fromTurn(data)
        if !ringEnabled {
            lines.contextFill = nil
            lines.ringNote = nil
            lines.ringNoteAlert = false
            lines.ringNoteDone = false
        }
        return lines
    }

    // MARK: -

    private static let dash = OverlayFormat.noValue

    private static func fastMark(_ mode: String) -> String {
        switch mode {
        case "on": return "⚡ "
        case "ultra": return "⚡⚡ "
        case "mixed": return "⚡* "
        default: return ""
        }
    }

    private static func waiting(_ status: String, data: CapsuleData) -> CapsuleLines {
        CapsuleLines(
            app: data.app, statusText: OverlayFormat.singleLine(status), running: false,
            primary: CapsuleMetric(label: "소모", expandedLabel: "소모 토큰", value: dash),
            middle: CapsuleMetric(label: "", expandedLabel: "소요 시간", value: dash),
            secondary: CapsuleMetric(label: "TPS", expandedLabel: "출력 토큰/초", value: dash, labelAfterValue: true, accent: true),
            subLine: nil, subLine2: nil, subLineLeft: nil, subLineLeftAlert: false, subLineLeftBar: nil,
            contextFill: nil, ringNote: nil, ringNoteAlert: false, ringNoteDone: false, workers: [],
            expandedRows: [], history: [], historyTitle: OverlayFormat.historyTitle,
            historyHeader: OverlayFormat.historyHeader, historyFooter: data.historyFooter)
    }

    private static func fromTurn(_ data: CapsuleData?) -> CapsuleLines {
        let t = data?.turn
        let count = OverlayFormat.count
        let primary = CapsuleMetric(label: t?.running == true ? "직전" : "소모", expandedLabel: "소모 토큰",
                                    value: t?.total.map(OverlayFormat.tokenCount) ?? dash)
        let speedLabel: String
        switch t?.fastMode {
        case "on": speedLabel = "⚡ TPS"
        case "ultra": speedLabel = "⚡⚡ TPS"
        case "mixed": speedLabel = "⚡* TPS"
        default: speedLabel = "TPS"
        }
        let secondary = CapsuleMetric(label: speedLabel, expandedLabel: "출력 토큰/초",
                                      value: t?.tokensPerSecond.map(OverlayFormat.rate) ?? dash,
                                      labelAfterValue: true, accent: true)
        let fast: String
        switch t?.fastMode {
        case "on": fast = "⚡ ON"
        case "ultra": fast = "⚡⚡ Ultrafast"
        case "off": fast = "OFF"
        case "mixed": fast = "⚡* 혼합 · 턴 도중 변경"
        default: fast = "확인 불가"
        }
        let state: String
        if let t { state = t.running && t.seconds != nil ? "진행 중 · 직전 완료 턴" : t.state } else { state = "집계 대기" }
        var rows = [
            DetailRow(label: "채팅", value: data?.threadTitle ?? "현재 채팅 확인 중"),
            DetailRow(label: "상태", value: state),
            DetailRow(label: "Fast 설정", value: fast),
            DetailRow(label: "전체 소모 토큰", value: count(t?.total)),
            DetailRow(label: "입력 토큰", value: count(t?.input)),
            DetailRow(label: "입력 중 캐시", value: count(t?.cached)),
            DetailRow(label: "출력 토큰", value: count(t?.output)),
            DetailRow(label: "소요 시간", value: t?.seconds.map(OverlayFormat.duration) ?? dash),
            DetailRow(label: "", value: t.flatMap { turn in turn.tokensPerSecond.map {
                "\(count(turn.output)) ÷ \(OverlayFormat.duration(turn.seconds ?? 0)) = \(OverlayFormat.rate($0)) TPS"
            } } ?? t?.problem ?? "완료 기록을 기다리는 중"),
            DetailRow(label: "", value: "도구·대기 포함 · 본 에이전트 · 로그 기준"),
            DetailRow(label: "모델 (도구 제외)", value: t?.modelTokensPerSecond.map { "\(OverlayFormat.rate($0)) TPS" } ?? dash),
            DetailRow(label: "", value: t.flatMap { turn in turn.modelTokensPerSecond.map { _ in
                "\(count(turn.ratedOutput)) ÷ 요청 \(turn.modelRequests)건 \(OverlayFormat.duration(turn.modelSeconds ?? 0)) · 도구 대기 제외 · 첫 응답 대기 포함"
            } } ?? t?.modelNote ?? telemetryWaiting),
        ]
        // Every Mac host app is one of Windows' 생성 apps (Claude, Codex, OpenCode, DSH, Antigravity, Paseo).
        let hasPure = data != nil
        if hasPure {
            rows.append(DetailRow(label: "생성 (대기 제외)", value: t?.pureTokensPerSecond.map { "\(OverlayFormat.rate($0)) TPS" } ?? dash))
            rows.append(DetailRow(label: "", value: t.flatMap { turn in turn.pureTokensPerSecond.map { _ in
                "\(count(turn.ratedOutput)) ÷ \(OverlayFormat.duration(turn.pureSeconds ?? 0)) · 요청마다 첫 응답 대기 제외"
            } } ?? t?.pureNote ?? telemetryWaiting))
        }
        if let t, let partial = t.modelPartial, t.modelTokensPerSecond != nil {
            rows.append(DetailRow(label: "", value: partial))
        }
        let status: String? = t == nil ? "현재 채팅 · 집계 대기" : t?.seconds == nil ? "작업 중 · 완료 후 표시" : nil
        let shown = status == nil
        return CapsuleLines(
            app: data?.app, statusText: status, running: t?.running == true,
            primary: primary,
            middle: CapsuleMetric(label: "", expandedLabel: "소요 시간", value: t?.seconds.map(OverlayFormat.duration) ?? dash),
            secondary: secondary,
            // Same turn as the main row, never a substitute value. 모델: requests with their wait for the first piece;
            // 생성: generating time only.
            subLine: shown ? t?.modelTokensPerSecond.map { "모델 \(OverlayFormat.rate($0)) TPS" } ?? "모델 —" : nil,
            subLine2: shown && hasPure ? t?.pureTokensPerSecond.map { "생성 \(OverlayFormat.rate($0)) TPS" } ?? "생성 —" : nil,
            subLineLeft: shown ? data?.cacheNote : nil,
            subLineLeftAlert: data?.cacheAlert == true,
            subLineLeftBar: shown ? data?.cacheBar : nil,
            contextFill: shown ? data?.contextFill : nil,
            ringNote: shown ? data?.ringNote : nil,
            ringNoteAlert: shown && data?.ringNoteAlert == true,
            ringNoteDone: shown && data?.ringNoteDone == true,
            workers: shown ? data?.workers ?? [] : [],
            expandedRows: rows,
            history: historyRows(data?.history),
            historyTitle: OverlayFormat.historyTitle,
            historyHeader: OverlayFormat.historyHeader,
            historyFooter: data?.historyFooter)
    }
}
