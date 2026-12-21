import Foundation
import Testing
@testable import CodexTokenCore

// Ported from the Windows self-checks (pc/tokenoverlay-main e0e3e10): AutoCapsuleChecks.cs (formats, note split),
// TurnChecks.cs (Codex cache hit, Fast labels, ring notice), ClaudeChecks.cs (model names, cache lines, ring notes),
// TelemetryChecks.cs (rate lines, details rows, recent-turn rows, durations). Only the pure-text checks; the turns the
// Windows checks read from logs are built here with the numbers those logs give.

private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

@Suite struct NumberFormats {
    @Test func tokenCountInManAndEok() {
        let cases: [(Int64, String)] = [
            (72_000_000, "7200만"), (48_263_448, "4826만"), (150_000_000, "1.5억"), (2_071_100, "207만"), (15_000, "2만"),
            (11_040_170, "1104만"), (99_994_999, "9999만"), (99_995_000, "1.0억"), (100_000_000, "1.0억"),
            (1_049_999_999, "10.5억"), (125_000_000, "1.3억"), (4_800, "4,800"),
        ]
        for (value, text) in cases { #expect(OverlayFormat.tokenCount(value) == text, "\(value)") }
    }

    @Test func contextCountStaysInKAndM() {
        #expect(OverlayFormat.contextCount(109_000) == "109.0k")
        #expect(OverlayFormat.contextCount(101_010) == "101.0k")
        #expect(OverlayFormat.contextCount(1_200_000) == "1.20M")
        #expect(OverlayFormat.contextCount(950) == "950")
    }

    @Test func durations() {
        let cases: [(Double, String)] = [
            (4.4, "4초"), (4.5, "5초"), (59.6, "1분 0초"), (62.3, "1분 2초"), (3725, "1시간 2분"), (3599.4, "59분 59초"), (-1, "0초"),
        ]
        for (seconds, text) in cases { #expect(OverlayFormat.duration(seconds) == text, "\(seconds)") }
    }

    /// .NET custom formats round half-up on 15 significant digits; Swift's printf would differ on these.
    @Test func dotNetRounding() {
        #expect(OverlayFormat.rate(22.055) == "22.06")
        #expect(OverlayFormat.rate(302 / 13.689) == "22.06")
        #expect(DotNetFormat.fixed(1.25, decimals: 1) == "1.3")
        #expect(DotNetFormat.fixed(0.125, decimals: 2) == "0.13")
        #expect(DotNetFormat.fixed(0.4, decimals: 0) == "0")
        #expect(DotNetFormat.fixed(9.995, decimals: 2) == "10.00")
        #expect(DotNetFormat.fixed(0.000001, decimals: 2) == "0.00")
        #expect(DotNetFormat.custom(1.049, minDecimals: 0, maxDecimals: 1) == "1")
        #expect(DotNetFormat.custom(1.5, minDecimals: 0, maxDecimals: 1) == "1.5")
        #expect(CacheStatusText.percent(cached: 101, input: 200) == "51%")
        #expect(DotNetFormat.grouped(1_234_567) == "1,234,567" && DotNetFormat.grouped(-1_234) == "-1,234" && DotNetFormat.grouped(999) == "999")
    }

    @Test func shortThreadIDAndWaitingTexts() {
        #expect(OverlayFormat.shortThreadID("019a2b3c-4d5e-6f70-8192-a3b4c5d6e7f8") == "019a…d6e7f8")
        #expect(OverlayFormat.shortThreadID("short-id") == "short-id")
        #expect(OverlayFormat.shortThreadID("abcdefghijkl\n") == "abcdefghijkl")
        #expect(TurnPresentation.switchingStatus(threadID: "019a2b3c-4d5e-6f70-8192-a3b4c5d6e7f8") == "채팅 019a…d6e7f8 집계 대기…")
        #expect(TurnPresentation.switchingStatus(threadID: " ") == "채팅 확인 중 집계 대기…")
        // A capsule with no numbers: the short status only, never the reader's reason (Windows OverlayContext.Tick).
        #expect(TurnPresentation.waitingStatus(chatID: nil) == "현재 채팅 확인 대기")
        #expect(TurnPresentation.waitingStatus(chatID: " ") == "현재 채팅 확인 대기")
        #expect(TurnPresentation.waitingStatus(chatID: "019a2b3c-4d5e-6f70-8192-a3b4c5d6e7f8") == "채팅 019a…d6e7f8 집계 대기…")
    }

    @Test func joinLines() {
        #expect(CacheStatusText.joinLines("a", nil, "b\nc") == "a\nb\nc")
        #expect(CacheStatusText.joinLines(nil, "") == nil)
        #expect(OverlayFormat.footerLines("a\nb") == ["a", "b"] && OverlayFormat.footerLines(nil).isEmpty)
    }

    @Test func modelNames() {
        #expect(ModelNames.short("claude-opus-5-5") == "Opus 5.5")
        #expect(ModelNames.short("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(ModelNames.short("gpt-6-astra") == "6 Astra")
        #expect(ModelNames.short("claude-fable-5-1[1m]+") == "Fable 5.1+")
        #expect(ModelNames.short(nil) == nil)
        #expect(ModelNames.short("<synthetic>") == "<synthetic>")
        #expect(ModelNames.short("gpt-6.2-sol") == "6.2 Sol")
    }
}

@Suite struct CacheTexts {
    // ClaudeChecks: r1 writes 100k (1 h) at 00:00:02, r2 reads 100k and writes 1k at 00:01:02.
    let lastAt = at("2026-10-05T00:01:02Z")
    func line(_ minutes: Double) -> String? {
        CacheStatusText.line(sessionInput: 201_020, sessionCached: 100_000, lastRequest: lastAt, ttlMinutes: 60,
                             lastContext: 101_010, now: lastAt.addingTimeInterval(minutes * 60))
    }
    func note(_ minutes: Double) -> String? {
        CacheStatusText.capsuleNote(lastRequest: lastAt, ttlMinutes: 60, lastContext: 101_010, now: lastAt.addingTimeInterval(minutes * 60))
    }
    func alert(_ minutes: Double) -> Bool {
        CacheStatusText.capsuleAlert(lastRequest: lastAt, ttlMinutes: 60, now: lastAt.addingTimeInterval(minutes * 60))
    }
    func bar(_ minutes: Double) -> CacheBar? {
        CacheStatusText.capsuleBar(lastRequest: lastAt, ttlMinutes: 60, now: lastAt.addingTimeInterval(minutes * 60))
    }

    @Test func claudeFooterLine() {
        #expect(line(13) == "캐시 유지 · 47분 남음 · 세션 캐시 읽기 50%")
        #expect(line(52.5) == "캐시 곧 만료 · 8분 남음 · 세션 캐시 읽기 50%")
        #expect(line(61) == "캐시 만료(추정) · 다시 보내면 101.0k 전체 재저장 · 세션 캐시 읽기 50%")
    }

    @Test func claudeCapsuleNoteAndAlert() {
        #expect(note(13) == "캐시 47분 남음" && !alert(13))
        #expect(note(52.5) == "캐시 8분 남음" && alert(52.5))
        #expect(note(61) == "캐시 만료 101.0k" && alert(61))
        #expect(CacheStatusText.capsuleNote(lastRequest: nil, ttlMinutes: nil, now: lastAt) == nil)
    }

    @Test func claudeBar() {
        let fresh = bar(13)
        #expect(fresh?.level == .fresh && abs((fresh?.fill ?? 0) - 47.0 / 60) < 1e-9)
        #expect(bar(30)?.level == .middle && bar(44.5)?.level == .middle && bar(45)?.level == .soon)
        #expect(bar(61) == nil && CacheStatusText.capsuleBar(lastRequest: nil, ttlMinutes: nil, now: lastAt) == nil)
    }

    @Test func compactedChat() {
        // p1 at 00:00:02 wrote 1k (1 h) and read 300k, then /compact: LastContext 0.
        let request = at("2026-10-05T00:00:02Z")
        func line(_ minutes: Double) -> String? {
            CacheStatusText.line(sessionInput: 301_010, sessionCached: 300_000, lastRequest: request, ttlMinutes: 60,
                                 compacted: true, now: lastAt.addingTimeInterval(minutes * 60))
        }
        func note(_ minutes: Double) -> String? {
            CacheStatusText.capsuleNote(lastRequest: request, ttlMinutes: 60, compacted: true, now: lastAt.addingTimeInterval(minutes * 60))
        }
        let lapsed = lastAt.addingTimeInterval(61 * 60), alive = lastAt.addingTimeInterval(13 * 60)
        #expect(note(61) == "캐시 만료 · 압축됨" && CacheStatusText.capsuleAlert(lastRequest: request, ttlMinutes: 60, now: lapsed))
        #expect(CacheStatusText.capsuleBar(lastRequest: request, ttlMinutes: 60, now: lapsed) == nil)
        #expect(line(61) == "캐시 만료(추정) · 압축됨 · 다시 보내면 요약부터 새로 저장 · 세션 캐시 읽기 100%")
        #expect(note(13) == "캐시 46분 남음" && CacheStatusText.capsuleBar(lastRequest: request, ttlMinutes: 60, now: alive)?.level == .fresh)
        #expect(!CacheStatusText.capsuleAlert(lastRequest: request, ttlMinutes: 60, now: alive))
        #expect(line(13) == "캐시 유지 · 46분 남음 · 압축됨 · 다음 요청 때 새로 저장 · 세션 캐시 읽기 100%")
    }

    @Test func readShareOnly() {
        #expect(CacheStatusText.line(sessionInput: 0, sessionCached: 0, now: lastAt) == nil)
        #expect(CacheStatusText.line(sessionInput: 1000, sessionCached: 960, now: lastAt) == "세션 캐시 읽기 96%")
    }

    @Test func codexHitShare() {
        let sent = at("2026-10-05T01:05:00Z")
        for minutes in [1.0, 31, 600] {
            let now = sent.addingTimeInterval(minutes * 60)
            #expect(CacheStatusText.capsuleNote(lastRequest: sent, ttlMinutes: nil, lastContext: 41_082, hitOnly: true,
                                                lastCached: 40_715, now: now) == "캐시히트 99.1%")
            #expect(CacheStatusText.capsuleBar(lastRequest: sent, ttlMinutes: nil, now: now) == nil)
            #expect(!CacheStatusText.capsuleAlert(lastRequest: sent, ttlMinutes: nil, now: now))
        }
        #expect(CacheStatusText.line(sessionInput: 300, sessionCached: 150, lastRequest: sent, lastContext: 41_082, hitOnly: true,
                                     lastCached: 40_715, now: sent.addingTimeInterval(600 * 60))
                == "마지막 요청 캐시히트 99.1% · 세션 캐시 읽기 50%")
        #expect(CacheStatusText.hitPercent(cached: 41_082, input: 41_082) == "100.0%")
        #expect(CacheStatusText.hitPercent(cached: 41_081, input: 41_082) == "99.9%")
        #expect(CacheStatusText.hitPercent(cached: 0, input: 41_082) == "0.0%")
        #expect(CacheStatusText.hitPercent(cached: 0, input: 0) == nil)
    }

    @Test func noteSplits() {
        #expect(SubLineParts.noteCount("캐시 만료 109.0k").map { [$0.label, $0.count] } == ["캐시 만료", "109.0k"])
        #expect(SubLineParts.noteCount("캐시 만료 1.20M") != nil)
        #expect(SubLineParts.noteCount("압축됨 · 새로 저장") == nil && SubLineParts.noteCount("캐시 47분 남음") == nil)
        #expect(SubLineParts.noteCount("캐시히트 99.1%") == nil)
        #expect(SubLineParts.notePercent("캐시히트 99.1%").map { [$0.label, $0.value] } == ["캐시히트", "99.1%"])
        #expect(SubLineParts.notePercent("캐시 만료 109.0k") == nil && SubLineParts.notePercent("캐시 47분 남음") == nil)
    }
}

@Suite struct ContextRing {
    @Test func notes() {
        #expect(ContextRingText.note(model: "claude-opus-5-5", limit: 400_000) == "Opus 5.5\n400K")
        #expect(ContextRingText.note(model: nil, limit: ContextRingText.defaultClaudeWindow) == "1M")
        #expect(ContextRingText.note(model: "gpt-6-astra", limit: 272_000) == "6 Astra\n272K")
        #expect(ContextRingText.note(model: "claude-opus-5-5", limit: 0) == nil)
        #expect(ContextRingText.note(model: nil, limit: 999_400) == "999K")
        #expect(ContextRingText.note(model: nil, limit: 1_048_576) == "1M")
        #expect(ContextRingText.note(model: nil, limit: 1_500_000) == "1.5M")
        #expect(ContextRingText.note(model: "claude-opus-5-5", limit: 600_000) == "Opus 5.5\n600K")
    }

    @Test func fillAndLevel() {
        #expect(ContextRingText.fill(context: 200_000, window: 400_000) == 0.5)
        #expect(ContextRingText.fill(context: 0, window: 400_000) == nil)
        #expect(ContextRingText.fill(context: 528_000, window: 600_000) == 0.88)
        #expect(ContextRingText.codexFill(used: 64_000, window: 256_000) == 0.25)
        #expect(ContextRingText.codexFill(used: 64_000, window: 0) == nil)
        #expect(ContextRingText.level(0.49) == .fresh && ContextRingText.level(0.5) == .middle && ContextRingText.level(0.8) == .soon)
        #expect(ContextRingText.percentText(0.88) == "88%" && ContextRingText.sweepDegrees(1.3) == 360)
    }
}

@Suite struct CapsulePresentation {
    // TelemetryChecks: a Claude turn of 302 output tokens over 13.689 s; requests 1.305 + 2.919 s, first-token waits
    // 0.305 + 0.919 s.
    static func claudeTurn() -> TurnStatistics {
        TurnStatistics(turnID: "t1", input: 2_000, output: 302, cached: 0, seconds: 13.689, state: "완료", running: false, problem: nil)
            .with(ModelRate(seconds: 4.224, requests: 2, note: nil, pureSeconds: 3.0))
    }
    static func data(_ turn: TurnStatistics?, app: HostApp = .claude) -> CapsuleData {
        var data = CapsuleData(app: app, threadID: "id")
        data.turn = turn
        return data
    }

    @Test func rateLines() {
        let two = TurnPresentation.create(Self.data(Self.claudeTurn()))
        #expect(two.subLine == "모델 71.50 TPS" && two.subLine2 == "생성 100.67 TPS" && two.secondary.value == "22.06")
        var noPure = Self.claudeTurn(); noPure.pureSeconds = nil
        #expect(TurnPresentation.create(Self.data(noPure)).subLine2 == "생성 —")
        #expect(TurnPresentation.create(Self.data(Self.claudeTurn(), app: .codex)).subLine2 == "생성 100.67 TPS")
        var missing = Self.claudeTurn(); missing.modelSeconds = nil; missing.modelNote = TurnPresentation.telemetryWaiting
        let missingShown = TurnPresentation.create(Self.data(missing))
        #expect(missingShown.subLine == "모델 —" && missingShown.secondary.value == "22.06")
        #expect(missingShown.expandedRows.contains { $0.value == TurnPresentation.telemetryWaiting })
        #expect(two.expandedRows.contains { $0.value == "71.50 TPS" } && two.expandedRows.contains { $0.value == "100.67 TPS" })
        #expect(two.expandedRows.contains { $0.value.hasSuffix("요청마다 첫 응답 대기 제외") })
        var unfinished = Self.claudeTurn(); unfinished.seconds = nil
        let status = TurnPresentation.create(Self.data(unfinished))
        #expect(status.subLine == nil && status.subLine2 == nil && status.statusText == "작업 중 · 완료 후 표시")
        #expect(TurnPresentation.create(Self.data(nil)).statusText == "현재 채팅 · 집계 대기")
        #expect(TurnPresentation.create(nil).statusText == "현재 채팅 · 집계 대기")
    }

    @Test func subLineSplitKeepsDashInNumberColumn() {
        #expect(SubLineParts("모델 71.50 TPS") == SubLineParts(label: "모델", value: "71.50", unit: "TPS"))
        let rate = SubLineParts("DeepSeek V4.1 Flash 247 TPS")
        #expect(rate.label == "DeepSeek V4.1 Flash" && rate.value == "247" && rate.unit == "TPS" && !rate.reservesUnitSlot)
        let dash = SubLineParts("생성 —")
        #expect(dash.label == "생성" && dash.value == "—" && dash.unit == "" && dash.reservesUnitSlot)
    }

    @Test func partialTelemetry() {
        let rate = ModelRate(seconds: 4.0, requests: 3, note: nil, output: 400, partial: "요청 4건 중 3건 기준 · 나머지는 계측 누락",
                             pureSeconds: 3.0)
        let rated = TurnStatistics(turnID: "t", input: 10_000, output: 450, cached: 0, seconds: 30, state: "완료", running: false, problem: nil)
            .with(rate)
        let shown = TurnPresentation.create(Self.data(rated))
        #expect(shown.subLine == "모델 100.00 TPS" && shown.subLine2 == "생성 133.33 TPS" && shown.secondary.value == "15.00")
        #expect(shown.expandedRows.contains { $0.value.contains("4건 중 3건") })
        #expect(shown.expandedRows.contains { $0.value.hasPrefix("400 ÷ 요청 3건") })
        #expect(shown.expandedRows.count == 15)
    }

    @Test func detailRows() {
        var data = Self.data(Self.claudeTurn())
        data.threadTitle = "작업 턴별 평균 토큰 속도 확인"
        let rows = TurnPresentation.create(data).expandedRows
        #expect(rows.map(\.label) == ["채팅", "상태", "Fast 설정", "전체 소모 토큰", "입력 토큰", "입력 중 캐시", "출력 토큰", "소요 시간",
                                       "", "", "모델 (도구 제외)", "", "생성 (대기 제외)", ""])
        #expect(rows.map(\.value) == [
            "작업 턴별 평균 토큰 속도 확인", "완료", "확인 불가", "2,302", "2,000", "0", "302", "14초",
            "302 ÷ 14초 = 22.06 TPS", "도구·대기 포함 · 본 에이전트 · 로그 기준", "71.50 TPS",
            "302 ÷ 요청 2건 4초 · 도구 대기 제외 · 첫 응답 대기 포함", "100.67 TPS", "302 ÷ 3초 · 요청마다 첫 응답 대기 제외",
        ])
        let empty = TurnPresentation.create(nil).expandedRows
        #expect(empty.map(\.value) == ["현재 채팅 확인 중", "집계 대기", "확인 불가", "—", "—", "—", "—", "—",
                                       "완료 기록을 기다리는 중", "도구·대기 포함 · 본 에이전트 · 로그 기준", "—", "계측 수집 대기"])
        var broken = Self.claudeTurn(); broken.output = nil; broken.problem = "턴 경계를 넘긴 지연 기록"; broken.state = "기록 불완전"
        #expect(TurnPresentation.create(Self.data(broken)).expandedRows[8].value == "턴 경계를 넘긴 지연 기록")
        #expect(TurnPresentation.create(Self.data(broken)).expandedRows[1].value == "기록 불완전")
    }

    @Test func fastLabelsAndRunning() {
        func shown(_ mode: String, running: Bool = false) -> CapsuleLines {
            var turn = Self.claudeTurn(); turn.fastMode = mode; turn.running = running
            return TurnPresentation.create(Self.data(turn))
        }
        #expect(shown("on").secondary.label == "⚡ TPS" && shown("off").secondary.label == "TPS")
        #expect(shown("mixed").secondary.label == "⚡* TPS" && shown("ultra").secondary.label == "⚡⚡ TPS")
        #expect(shown("ultra").secondary.split == ("⚡⚡", "TPS") && shown("mixed").secondary.split == ("⚡*", "TPS"))
        #expect(shown("off").secondary.split == ("", "TPS"))
        let primary = shown("off").primary
        #expect(primary.split == (primary.label, "") && primary.label == "소모" && primary.value == "2,302")
        #expect(shown("on").expandedRows[2].value == "⚡ ON" && shown("ultra").expandedRows[2].value == "⚡⚡ Ultrafast")
        #expect(shown("off").expandedRows[2].value == "OFF" && shown("mixed").expandedRows[2].value == "⚡* 혼합 · 턴 도중 변경")
        let busy = shown("off", running: true)
        #expect(busy.running && busy.primary.label == "직전" && busy.expandedRows[1].value == "진행 중 · 직전 완료 턴")
        #expect(shown("off").middle.value == "14초" && shown("off").secondary.accent && !shown("off").primary.accent)
    }

    @Test func tokenValueOnCapsule() {
        var big = Self.claudeTurn(); big.input = 48_263_448 - 302
        #expect(TurnPresentation.create(Self.data(big)).primary.value == "4826만")
    }

    @Test func ringAndCacheNote() {
        var data = Self.data(Self.claudeTurn(), app: .codex)
        data.ringNote = "6.2 Sol\n압축 좋음"; data.ringNoteAlert = true; data.contextFill = 0.63
        data.cacheNote = "캐시히트 98.2%"
        let hinted = TurnPresentation.create(data)
        #expect(hinted.ringNoteAlert && hinted.ringNote == "6.2 Sol\n압축 좋음" && hinted.contextFill == 0.63)
        #expect(hinted.subLineLeft == "캐시히트 98.2%" && hinted.subLineLeftBar == nil)
        let off = TurnPresentation.create(data, ringEnabled: false)
        #expect(off.ringNote == nil && off.contextFill == nil && !off.ringNoteAlert && off.subLineLeft == "캐시히트 98.2%")

        // ClaudeChecks: the capsule's lower line, cache time left in its bar, model rate on the right.
        var turn = TurnStatistics(turnID: "c2", input: 101_010, output: 10, cached: 100_000, seconds: 2, state: "완료", running: false, problem: nil)
        turn.modelNote = TurnPresentation.telemetryWaiting
        var claude = Self.data(turn)
        claude.cacheNote = "캐시 47분 남음"; claude.cacheBar = CacheBar(fill: 0.78, level: .fresh)
        let noted = TurnPresentation.create(claude)
        #expect(noted.subLine == "모델 —" && noted.subLineLeft == "캐시 47분 남음" && !noted.subLineLeftAlert && noted.subLineLeftBar?.level == .fresh)

        // A status capsule carries no ring, note or rate lines.
        var waiting = data; waiting.turn = nil
        let status = TurnPresentation.create(waiting)
        #expect(status.ringNote == nil && status.contextFill == nil && status.subLineLeft == nil && !status.ringNoteAlert)
    }

    @Test func waitingStateFromData() {
        var data = CapsuleData(app: .claude, threadID: "")
        data.status = TurnPresentation.startupStatus
        data.historyFooter = "이번주 17(토)~ · PC 35%"
        let lines = TurnPresentation.create(data)
        #expect(lines.statusText == "현재 채팅 확인 중…" && lines.app == .claude && lines.subLine == nil)
        #expect(lines.historyFooterLines == ["이번주 17(토)~ · PC 35%"] && lines.history.isEmpty && lines.hasHistoryPanel)
    }
}

@Suite struct RecentTurnRows {
    // TelemetryChecks: Claude turns h7..h3, each 10 s with n×100 output; requests 5 s each except h4 (no telemetry).
    static func listed() -> TurnHistory {
        TurnHistory(turns: (3...7).reversed().map { n in
            var turn = TurnStatistics(turnID: "h\(n)", input: Int64(n * 100), output: Int64(n * 100), cached: Int64(n * 50), seconds: 10,
                                      state: "완료", running: false, problem: nil)
            if n != 4 { turn = turn.with(ModelRate(seconds: 5, requests: 1, note: nil, pureSeconds: 4)) }
            turn.model = "claude-opus-5-5"
            return turn
        })
    }

    @Test func rows() {
        let rows = TurnPresentation.historyRows(Self.listed())
        #expect(rows.count == 5)
        #expect(rows[0] == HistoryRow(when: "1턴 전", tokens: "1,400", seconds: "10초", rate: "70.00", model: "140.00",
                                      modelName: "Opus 5.5", cache: "50%"))
        #expect(rows[3].when == "4턴 전" && rows[3].rate == "40.00" && rows[3].model == "—")
        #expect(TurnPresentation.historyRows(nil).isEmpty)
        var data = CapsuleData(app: .claude, threadID: "id")
        data.turn = CapsulePresentation.claudeTurn()
        data.history = Self.listed()
        #expect(TurnPresentation.create(data).history.count == 5)
        data.history = nil
        #expect(TurnPresentation.create(data).history.isEmpty)
        #expect(TurnPresentation.create(data).historyHeader == ["", "소모", "시간", "전체", "모델", "캐시", "모델명"])
    }

    @Test func fastMarks() {
        var turns = Self.listed().turns
        turns[0].fastMode = "on"; turns[1].fastMode = "mixed"; turns[2].fastMode = "off"
        let rows = TurnPresentation.historyRows(TurnHistory(turns: Array(turns[0...2])))
        #expect(rows[0].rate == "⚡ 70.00" && rows[1].rate == "⚡* 60.00" && rows[2].rate == "50.00" && !rows[0].model.contains("⚡"))
        turns[0].fastMode = "ultra"
        #expect(TurnPresentation.historyRows(TurnHistory(turns: [turns[0]]))[0].rate == "⚡⚡ 70.00")
    }

    @Test func cacheColumn() {
        // ClaudeChecks: c2 read 100k of 101,010; c1 wrote its whole context (rebuilt).
        let c2 = TurnStatistics(turnID: "c2", input: 101_010, output: 10, cached: 100_000, seconds: 2, state: "완료", running: false, problem: nil)
        var c1 = TurnStatistics(turnID: "c1", input: 100_010, output: 10, cached: 0, seconds: 2, state: "완료", running: false, problem: nil)
        c1.restored = true
        let rows = TurnPresentation.historyRows(TurnHistory(turns: [c2, c1]))
        #expect(rows[0].cache == "99%" && rows[1].cache == "↻ 0%" && rows[0].modelName == "—")
    }
}
