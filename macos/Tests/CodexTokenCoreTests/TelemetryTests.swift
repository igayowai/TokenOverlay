import Compression
import Foundation
import Testing
@testable import CodexTokenCore

// Port of the Windows TelemetryChecks.cs (pc/tokenoverlay-main e0e3e10). Checks that drive the capsule drawing,
// TurnPresentation, ClaudeTurnReader or TurnStatisticsReader belong to those parts and are left to their ports; where
// such a check also pins a number this part computes, the number is checked here through TurnStatistics.

// MARK: helpers (the same shapes the Windows checks send)

private func attr(_ key: String, _ value: Any) -> [String: Any] {
    if let text = value as? String { return ["key": key, "value": ["stringValue": text]] }
    return ["key": key, "value": ["intValue": "\(value)"]]
}

private func body(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func spans(_ items: [[String: Any]]) -> Data {
    body(["resourceSpans": [["scopeSpans": [["spans": items]]]]])
}

private func logs(_ items: [[String: Any]]) -> Data {
    body(["resourceLogs": [["scopeLogs": [["logRecords": items]]]]])
}

private func claudeRequest(_ requestID: String?, _ ms: Int, source: String = "sdk", ttft: Int? = nil) -> [String: Any] {
    var attributes: [[String: Any]] = [attr("duration_ms", ms), attr("output_tokens", 1), attr("query_source_safe", source),
                                       attr("user.email", "someone@example.com")]
    if let requestID { attributes.append(attr("request_id", requestID)) }
    if let ttft { attributes.append(attr("ttft_ms", ttft)) }
    let spanID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
    return ["name": "claude_code.llm_request", "spanId": spanID, "attributes": attributes]
}

private func ingest(_ store: TelemetryStore, _ data: Data) {
    try! store.ingest(data)
}

private func near(_ value: Double?, _ expected: Double, _ tolerance: Double = 1e-9) -> Bool {
    guard let value else { return false }
    return abs(value - expected) < tolerance
}

// Codex: the measured builtin-sleep case (19 + 203 tokens, 2914.3498 + 8935.1818 ms, 16.825 s turn).
private let codexStart = ISO8601DateFormatter().date(from: "2026-10-05T01:00:00Z")!
private let codexStartMs = Int64(codexStart.timeIntervalSince1970 * 1000)

private func nano(_ seconds: Double) -> Int64 {
    (codexStartMs + Int64(seconds * 1000)) * 1_000_000
}

private func span(_ id: String, _ parent: String?, _ name: String, _ from: Double, _ to: Double, turn: String? = nil) -> [String: Any] {
    var attributes = [attr("thread.id", 18)]
    if let turn { attributes.append(attr("turn_id", turn)) }
    return ["spanId": id, "parentSpanId": parent ?? "", "name": name,
            "startTimeUnixNano": String(nano(from)),
            "endTimeUnixNano": String(nano(from) + Int64(((to - from) * 1e9).rounded(.toNearestOrEven))),
            "attributes": attributes]
}

private func counted(_ at: Double, _ output: Int64, lastItem: Double? = nil) -> CountedResponse {
    CountedResponse(at: codexStart.addingTimeInterval(at), output: output, lastItem: lastItem.map { codexStart.addingTimeInterval($0) })
}

private func codexWait(_ at: Double, ttft: Int, output: Int) -> [String: Any] {
    ["timeUnixNano": "0", "observedTimeUnixNano": String(nano(at)),
     "attributes": [attr("event.name", "codex.sse_event"), attr("event.kind", "response.completed"), attr("ttft_ms", ttft),
                    attr("output_token_count", output), attr("conversation.id", "thread-1")]]
}

private let turnID = "turn-1"
private let codexCounted = [counted(3.916, 19), counted(16.737, 203)]

private func scratch(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlayTelemetryTests-\(UUID().uuidString)")
        .appendingPathComponent(name)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    return url
}

private func cached(_ url: URL, _ section: String, _ id: String) -> Bool {
    guard let data = try? Data(contentsOf: url),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rows = root[section] as? [[Any]] else { return false }
    return rows.contains { ($0.first as? String) == id }
}

/// The Claude store as the Windows checks build it (req_a, req_b, classifier, null id, req_nowait).
private func measuredClaudeStore() -> TelemetryStore {
    let store = TelemetryStore()
    ingest(store, spans([claudeRequest("req_a", 1305, ttft: 305)]))
    ingest(store, spans([claudeRequest("req_b", 2919, ttft: 919), claudeRequest("req_classifier", 1098, source: "agent_classifier"),
                         claudeRequest(nil, 10)]))
    ingest(store, spans([claudeRequest("req_a", 1305, ttft: 305)]))
    ingest(store, spans([claudeRequest("req_nowait", 1500)]))
    return store
}

/// The Codex store as the Windows checks leave it before the cache checks.
private func measuredCodexStore() -> TelemetryStore {
    let codex = TelemetryStore()
    ingest(codex, spans([span("s1", "w1", "responses_websocket.stream_request", 1.0, 3.9143498),
                         span("w1", "t1", "stream_request", 0.99, 1.0), span("pre", "boot", "responses_websocket.stream_request", -5, -4.5)]))
    ingest(codex, spans([span("t1", "run", "try_run_sampling_request", 0.9, 6.79, turn: turnID), span("run", nil, "run_turn", 0, 16.825)]))
    ingest(codex, spans([span("s2", "w2", "responses_websocket.stream_request", 7.8, 16.7351818),
                         span("w2", "t2", "stream_request", 7.79, 7.8), span("t2", "run", "try_run_sampling_request", 7.7, 16.74, turn: turnID)]))
    ingest(codex, spans([span("cut", "wc", "responses_websocket.stream_request", 4.0, 6.5), span("wc", "t1", "stream_request", 3.99, 4.0),
                         span("compact", "wk", "responses_websocket.stream_request", 20, 115.9), span("wk", "t2", "stream_request", 19.99, 20)]))
    ingest(codex, logs([codexWait(3.9144, ttft: 800, output: 19)]))
    ingest(codex, logs([codexWait(16.7851818, ttft: 5000, output: 999), codexWait(16.7351818, ttft: 1500, output: 203)]))
    return codex
}

// MARK: Claude

@Suite struct TelemetryClaudeChecks {
    @Test func measuredDesktopCase() {
        // 79 + 223 tokens, 1305 + 2919 ms, 13.689 s turn; 305 + 919 ms waited for the first piece.
        let store = TelemetryStore()
        let none = store.claudeTurn(requestIDs: ["req_a", "req_b"])
        #expect(none.seconds == nil && none.note == ModelRate.waiting, "no telemetry: model rate stays empty")
        ingest(store, spans([claudeRequest("req_a", 1305, ttft: 305)]))
        let partial = store.claudeTurn(requestIDs: ["req_a", "req_b"])
        #expect(partial.seconds == nil && partial.requests == 1 && (partial.note ?? "").contains("1/2"),
                "partially collected turn is not presented as an average")
        ingest(store, spans([claudeRequest("req_b", 2919, ttft: 919), claudeRequest("req_classifier", 1098, source: "agent_classifier"),
                             claudeRequest(nil, 10)]))
        ingest(store, spans([claudeRequest("req_a", 1305, ttft: 305)]))
        let claude = store.claudeTurn(requestIDs: ["req_a", "req_b", "req_a"])
        #expect(claude.requests == 2 && near(claude.seconds, 4.224) && near(claude.pureSeconds, 3.0),
                "late/duplicate records counted once; auxiliary request absent from the session log is excluded")
        #expect(store.claudeTurn(requestIDs: ["req_other"]).seconds == nil, "another turn's requests are never substituted")
        ingest(store, spans([claudeRequest("req_nowait", 1500)]))
        let untimed = store.claudeTurn(requestIDs: ["req_a", "req_nowait"])
        #expect(untimed.seconds == 2.805 && untimed.pureSeconds == nil && untimed.requests == 2 && (untimed.pureNote ?? "").contains("첫 토큰 대기"),
                "a request without its first-piece wait leaves 생성 empty (모델 still shown)")

        // TurnStatistics side of "Claude turn: 22.06 TPS whole turn, 71.50 TPS (모델), 100.67 TPS (생성)".
        let turn = TurnStatistics(turnID: "t1", input: 4, output: 302, cached: 0, seconds: 13.689, state: "완료", running: false,
                                  problem: nil).with(store.claudeTurn(requestIDs: ["req_a", "req_b"]))
        #expect(near(turn.tokensPerSecond, 22.06, 0.01) && near(turn.modelTokensPerSecond, 71.50, 0.01)
                && near(turn.pureTokensPerSecond, 100.67, 0.01))
    }

    @Test func logEventsAndSpans() throws {
        let logOnly = TelemetryStore()
        ingest(logOnly, logs([["attributes": [attr("event.name", "api_request"), attr("request_id", "req_l"), attr("duration_ms", 1300),
                                              attr("ttft_ms", 300)]]]))
        let fromLog = logOnly.claudeTurn(requestIDs: ["req_l"])
        #expect(fromLog.seconds == 1.3 && fromLog.pureSeconds == 1.0, "api_request log is accepted when the span is missing")
        ingest(logOnly, spans([claudeRequest("req_l", 1305)]))
        let spanned = logOnly.claudeTurn(requestIDs: ["req_l"])
        #expect(spanned.seconds == 1.305 && near(spanned.pureSeconds, 1.005), "span duration replaces the log duration for the same request")
        ingest(logOnly, logs([["attributes": [attr("event.name", "api_request"), attr("request_id", "req_t"), attr("duration_ms", 2000),
                                              attr("ttft_ms", 800)]]]))
        ingest(logOnly, spans([claudeRequest("req_t", 2010)]))
        let waited = logOnly.claudeTurn(requestIDs: ["req_t"])
        #expect(logOnly.claudeRequestsWithTtft == 2 && waited.seconds == 2.01 && near(waited.pureSeconds, 1.21),
                "first-piece wait kept from the event when the span replaces the duration")
        let cache = scratch("model-rate-cache.json")
        try logOnly.save(to: cache)
        let restored = TelemetryStore()
        #expect(restored.load(from: cache) && restored.claudeRequestsWithTtft == 2
                && restored.claudeTurn(requestIDs: ["req_t"]).pureSeconds == logOnly.claudeTurn(requestIDs: ["req_t"]).pureSeconds,
                "first-piece wait survives a restart")
        // The newer event name is read too.
        ingest(restored, logs([["attributes": [attr("event.name", "claude_code.api_request"), attr("request_id", "req_n"),
                                               attr("duration_ms", 900)]]]))
        #expect(restored.claudeTurn(requestIDs: ["req_n"]).seconds == 0.9)
    }

    @Test func lostRequest() {
        // A request lost while the overlay was closed (seen 2026-11-18: 1 of 35 in an update's 12 s gap).
        let lostAt = ISO8601DateFormatter().date(from: "2026-11-18T13:31:41Z")!
        let lost = TelemetryStore()
        ingest(lost, spans([claudeRequest("p1", 1000, ttft: 200), claudeRequest("p2", 2000, ttft: 500), claudeRequest("p3", 1000, ttft: 300)]))
        func sent(_ id: String, _ output: Int64, _ at: Double) -> ClaudeResponse {
            ClaudeResponse(requestID: id, output: output, at: lostAt.addingTimeInterval(at))
        }
        let responses = [sent("p1", 100, 1), sent("p2", 200, 5), sent("p2", 200, 5), sent("p3", 100, 8), sent("p4", 50, 12)]
        let mostly = lost.claudeTurn(responses, now: lostAt.addingTimeInterval(60))
        #expect(mostly.seconds == 4.0 && mostly.requests == 3 && mostly.output == 400 && mostly.note == nil && near(mostly.pureSeconds, 3.0)
                && (mostly.partial ?? "").contains("4건 중 3건"),
                "most requests collected and the rest long past: rated over the collected ones")
        #expect(mostly.partial == "요청 4건 중 3건 기준 · 나머지는 계측 누락")
        let waiting = lost.claudeTurn(responses, now: lostAt.addingTimeInterval(20))
        #expect(waiting.seconds == nil && waiting.output == nil && (waiting.note ?? "").contains("3/4"),
                "a missing request still within telemetry's arrival time keeps the rate empty")
        #expect(waiting.note == "계측 일부 누락 (3/4)" && waiting.pureNote == waiting.note)
        #expect(lost.claudeTurn([sent("p1", 100, 1), sent("q2", 100, 2), sent("q3", 100, 3)], now: lostAt.addingTimeInterval(600)).seconds == nil,
                "fewer than half collected: no rate")
        let all = lost.claudeTurn([sent("p1", 100, 1), sent("p2", 200, 5)], now: lostAt.addingTimeInterval(60))
        #expect(all.seconds == 3.0 && all.output == nil && all.partial == nil, "all collected: the turn's own output, no note")
        // A missing response without a time is never "long past".
        #expect(lost.claudeTurn([sent("p1", 100, 1), sent("p2", 200, 5), ClaudeResponse(requestID: "p9", output: 10)],
                                now: lostAt.addingTimeInterval(600)).seconds == nil)
        // Exactly half collected is enough (found·2 ≥ n).
        #expect(lost.claudeTurn([sent("p1", 100, 1), sent("x2", 100, 2)], now: lostAt.addingTimeInterval(600)).seconds == 1.0)
        // TurnStatistics side of "the capsule shows 모델 and 생성 over the collected requests, TPS over the whole turn".
        let rated = TurnStatistics(turnID: "t", input: 10_000, output: 450, cached: 0, seconds: 30, state: "완료", running: false,
                                   problem: nil).with(mostly)
        #expect(near(rated.modelTokensPerSecond, 100.0) && near(rated.pureTokensPerSecond, 133.33, 0.01) && near(rated.tokensPerSecond, 15.0)
                && rated.modelPartial == mostly.partial && rated.ratedOutput == 400)
    }

    @Test func noResponsesAndMissingWait() {
        let store = TelemetryStore()
        #expect(store.claudeTurn([]) == ModelRate.empty)
        let none = store.claudeTurn(requestIDs: ["req_x"])
        #expect(none.note == ModelRate.waiting && none.pureNote == ModelRate.waiting && none.requests == 0)
        // A response logged without a request id is counted as missing.
        ingest(store, spans([claudeRequest("r1", 1000, ttft: 100)]))
        #expect(store.claudeTurn(requestIDs: ["r1", nil]).note == "계측 일부 누락 (1/2)")
    }

    @Test func historyRates() {
        // Recent-turn list: each turn's own model rate (5000 ms per request, turn h4 without telemetry).
        let store = TelemetryStore()
        for n in 1...7 where n != 4 { ingest(store, spans([claudeRequest("hreq\(n)", 5000, ttft: 1000)])) }
        let h7 = TurnStatistics(turnID: "h7", input: 2, output: 700, cached: 0, seconds: 10, state: "완료", running: false, problem: nil)
            .with(store.claudeTurn(requestIDs: ["hreq7"]))
        #expect(near(h7.tokensPerSecond, 70) && near(h7.modelTokensPerSecond, 140), "history row carries that turn's own model rate")
        let h4 = TurnStatistics(turnID: "h4", input: 2, output: 400, cached: 0, seconds: 10, state: "완료", running: false, problem: nil)
            .with(store.claudeTurn(requestIDs: ["hreq4"]))
        #expect(h4.modelTokensPerSecond == nil && h4.modelNote == ModelRate.waiting, "turn without telemetry has no model rate")
    }
}

// MARK: Codex

@Suite struct TelemetryCodexChecks {
    @Test func measuredBuiltinSleepCase() {
        let codex = TelemetryStore()
        // Children arrive before the ancestors that name the turn.
        ingest(codex, spans([span("s1", "w1", "responses_websocket.stream_request", 1.0, 3.9143498),
                             span("w1", "t1", "stream_request", 0.99, 1.0), span("pre", "boot", "responses_websocket.stream_request", -5, -4.5)]))
        #expect(codex.codexTurn(turnID, responses: codexCounted).seconds == nil, "ancestor not received yet: no rate")
        ingest(codex, spans([span("t1", "run", "try_run_sampling_request", 0.9, 6.79, turn: turnID), span("run", nil, "run_turn", 0, 16.825)]))
        let one = codex.codexTurn(turnID, responses: codexCounted)
        #expect(one.seconds == nil && one.requests == 1, "one of two responses has its request: partial, not an average")
        ingest(codex, spans([span("s2", "w2", "responses_websocket.stream_request", 7.8, 16.7351818),
                             span("w2", "t2", "stream_request", 7.79, 7.8), span("t2", "run", "try_run_sampling_request", 7.7, 16.74, turn: turnID)]))
        let rate = codex.codexTurn(turnID, responses: codexCounted)
        #expect(rate.requests == 2 && (rate.worstOffsetMs ?? 99) < 5 && near(rate.seconds, 11.8495316, 1e-6),
                "Codex turn: each counted response paired with the request ending at that moment; prewarm and tool wait excluded")
        #expect(abs(222 / rate.seconds! - 18.73) < 0.01 && abs(222 / 16.825 - 13.19) < 0.01, "Codex rates 13.19 / 18.73 TPS reproduced")
        ingest(codex, spans([span("s2", "w2", "responses_websocket.stream_request", 7.8, 16.7351818)]))
        #expect(near(codex.codexTurn(turnID, responses: codexCounted).seconds, 11.8495316, 1e-6), "duplicate span export ignored")
        #expect(codex.codexTurn("turn-2", responses: codexCounted).seconds == nil, "other turn of the same chat gets no value")
        let extra = codex.codexTurn(turnID, responses: codexCounted + [counted(30, 50)])
        #expect(extra.seconds == nil && extra.requests == 2, "a counted response with no request near it keeps the turn partial")
        #expect(extra.note == "계측 일부 누락 (2/3)")
        #expect(codex.codexTurn(turnID, responses: []).seconds == nil, "no counted response: nothing to rate")
        let lagged = codex.codexTurn(turnID, responses: [counted(3.9143498 + 3.7, 19), counted(16.7351818 + 0.7, 203)])
        #expect(lagged.requests == 2 && (lagged.worstOffsetMs ?? 0) > 3600 && (lagged.worstOffsetMs ?? 0) < 3800
                && near(lagged.seconds, 11.8495316, 1e-6),
                "token record written after the tools that followed the request (measured 3.7 s) is still paired with it")
        let skipped = codex.codexTurn(turnID, responses: [counted(3.916, 19), counted(5.5, 40), counted(16.737, 203)])
        #expect(skipped.seconds == nil && skipped.requests == 2, "a record whose own request was not collected is not handed an earlier request")
        #expect(codex.codexTurn(turnID, responses: [counted(0.5, 19), counted(16.737, 203)]).seconds == nil,
                "a record before any request ended is not paired")

        // Cut-off request and context compaction run under the turn, but the log counts no output for them.
        ingest(codex, spans([span("cut", "wc", "responses_websocket.stream_request", 4.0, 6.5), span("wc", "t1", "stream_request", 3.99, 4.0),
                             span("compact", "wk", "responses_websocket.stream_request", 20, 115.9), span("wk", "t2", "stream_request", 19.99, 20)]))
        let withExtras = codex.codexTurn(turnID, responses: codexCounted)
        #expect(withExtras.requests == 2 && withExtras.note == nil && near(withExtras.seconds, 11.8495316, 1e-6),
                "requests the log counted no response for (cut off, compaction) add neither tokens nor time")
        let three = codex.codexTurn(turnID, responses: [counted(3.916, 19), counted(6.52, 40), counted(16.737, 203)])
        #expect(three.requests == 3 && near(three.seconds, 14.3495316, 1e-6), "the same request does count once the log has a response for it")

        // Codex's wait for the first piece: a log record written as each request ends, with no span id.
        let noWait = codex.codexTurn(turnID, responses: codexCounted)
        #expect(noWait.pureSeconds == nil && (noWait.pureNote ?? "").contains("첫 토큰 대기"), "Codex: no first-piece wait received yet leaves 생성 empty")
        ingest(codex, logs([codexWait(3.9144, ttft: 800, output: 19)]))
        let oneWait = codex.codexTurn(turnID, responses: codexCounted)
        #expect(oneWait.pureSeconds == nil && (oneWait.pureNote ?? "").contains("(1/2)"), "one request's wait of two: 생성 stays empty")
        #expect(oneWait.pureNote == "첫 토큰 대기 계측 없음 (1/2)")
        // Another chat's request ended 50 ms later with a different output.
        ingest(codex, logs([codexWait(16.7851818, ttft: 5000, output: 999), codexWait(16.7351818, ttft: 1500, output: 203)]))
        let pure = codex.codexTurn(turnID, responses: codexCounted)
        #expect(near(pure.pureSeconds, 9.5495316, 1e-6) && near(pure.seconds, 11.8495316, 1e-6),
                "Codex 생성: each request less its own wait, the other chat's wait at the same moment left out")
        ingest(codex, logs([codexWait(16.7351818, ttft: 1500, output: 203)]))
        #expect(near(codex.codexTurn(turnID, responses: codexCounted).pureSeconds, 9.5495316, 1e-6), "a re-sent wait record is not counted twice")
        #expect(codex.isDirty, "new telemetry marks the store for saving")
    }

    @Test func spanClosedEarly() {
        // Measured 2026-10-18: the span closed 2.7 s into a request whose reply the log kept writing for 40 s.
        let store = TelemetryStore()
        ingest(store, spans([span("q1", "qw", "responses_websocket.stream_request", 1.0, 3.7), span("qw", "qt", "stream_request", 0.99, 1.0),
                             span("qt", nil, "try_run_sampling_request", 0.9, 41.0, turn: "turn-short")]))
        let long = store.codexTurn("turn-short", responses: [counted(40.9, 1415, lastItem: 40.2)])
        #expect(long.requests == 1 && near(long.seconds, 39.2, 0.01), "a span that closed early runs on to the model's last output in the log")
        #expect(near(store.codexTurn("turn-short", responses: [counted(40.9, 1415, lastItem: 2.0)]).seconds, 2.7, 1e-6)
                && near(store.codexTurn("turn-short", responses: [counted(40.9, 1415)]).seconds, 2.7, 1e-6),
                "output written before the span ended, or none at all: the span's own length")
        #expect(near(store.codexTurn("turn-short", responses: [counted(40.9, 1415, lastItem: 60)]).seconds, 40.1, 0.01),
                "output stamped after its own token record is held to that record's time")
    }

    @Test func orphanRequests() {
        // Seen 2026-11-19: a request whose span two levels up never arrived knows no turn. Its own wait record (same
        // end, same output) ties it to the response the turn counted right after it.
        let orphaned = TelemetryStore()
        ingest(orphaned, spans([span("o1", "ow", "responses_websocket.stream_request", 1.0, 3.9), span("ow", "ot", "stream_request", 0.99, 1.0),
                                span("ot", nil, "try_run_sampling_request", 0.9, 4.0, turn: "turn-o"),
                                span("o2", "ox", "responses_websocket.stream_request", 5.0, 7.9), span("ox", "gone", "stream_request", 4.99, 5.0)]))
        let orphanCounted = [counted(3.95, 19), counted(8.1, 273)]
        let first = orphaned.codexTurn("turn-o", responses: orphanCounted)
        #expect(first.seconds == nil && first.requests == 1, "a request of unknown turn with no wait record of its own is not taken")
        ingest(orphaned, logs([codexWait(7.9, ttft: 900, output: 274)]))
        let other = orphaned.codexTurn("turn-o", responses: orphanCounted)
        #expect(other.seconds == nil && other.requests == 1, "a wait record at the same moment with another output does not tie it")
        ingest(orphaned, logs([codexWait(3.9, ttft: 700, output: 19), codexWait(7.9, ttft: 1000, output: 273)]))
        let tied = orphaned.codexTurn("turn-o", responses: orphanCounted)
        #expect(tied.requests == 2 && tied.note == nil && near(tied.seconds, 5.8, 1e-6) && near(tied.pureSeconds, 4.1, 1e-6),
                "a request of unknown turn tied by its own wait record (same end, same output) fills 모델 and 생성")
        #expect(orphaned.codexTurn("turn-o", responses: [counted(3.95, 19), counted(7.5, 273), counted(8.1, 273)]).seconds == nil,
                "it is not taken by a response counted before it ended")
        ingest(orphaned, spans([span("o3", "oy", "responses_websocket.stream_request", 2.0, 3.0), span("oy", "gone", "stream_request", 1.99, 2.0)]))
        ingest(orphaned, logs([codexWait(3.0, ttft: 300, output: 55)]))
        #expect(orphaned.codexTurn("turn-o", responses: [counted(3.95, 19), counted(9.0, 55)]).seconds == nil,
                "nor by a response after the turn's previous one when it ended before that one")
        // A turn with none of its own requests still shows nothing.
        #expect(orphaned.codexTurn("turn-none", responses: [counted(8.1, 273)]) == ModelRate.empty)
    }

    @Test func eviction() throws {
        // Heavy use: the span tree is evicted long before the requests are; a resolved request must survive that.
        let busy = TelemetryStore(maxSpans: 40)
        ingest(busy, spans([span("b1", "bw", "responses_websocket.stream_request", 1, 3), span("bw", "bt", "stream_request", 0.99, 1)]))
        ingest(busy, spans([span("bt", nil, "try_run_sampling_request", 0.9, 3.1, turn: "turn-busy")]))
        for batch in 0..<10 {
            ingest(busy, spans((0..<30).map { span("fill-\(batch)-\($0)", nil, "fs.get_metadata", 5, 5.001) }))
        }
        let rate = busy.codexTurn("turn-busy", responses: [counted(3.01, 100)])
        #expect(rate.seconds == 2 && rate.requests == 1, "request keeps its turn after the surrounding spans are evicted")
        let cache = scratch("telemetry-busy-cache.json")
        try busy.save(to: cache)
        let restored = TelemetryStore(maxSpans: 40)
        restored.load(from: cache)
        for batch in 0..<10 {
            ingest(restored, spans((0..<30).map { span("again-\(batch)-\($0)", nil, "fs.get_metadata", 5, 5.001) }))
        }
        try restored.save(to: cache)
        let savedText = String(decoding: try Data(contentsOf: cache), as: UTF8.self)
        #expect(TelemetryStore().load(from: cache) && savedText.contains("turn-busy"),
                "and stays in the cache across restarts under heavy use")
    }

    @Test func unresolvedStreamAncestorsProtectedFromEviction() {
        let store = TelemetryStore(maxSpans: 20)
        // Stream arrives with intermediate parent chain before the root turn span arrives.
        ingest(store, spans([
            span("s1", "mid1", "responses_websocket.stream_request", 1, 3),
            span("mid1", "mid2", "stream_request", 0.99, 1),
            span("mid2", "root-turn", "sampling_wrapper", 0.95, 1),
        ]))
        #expect(store.codexTurn("turn-protected", responses: [counted(3.01, 100)]).seconds == nil)
        // Flood 50 unrelated non-stream spans (> 2.5x maxSpans) while s1 is still unresolved.
        ingest(store, spans((0..<50).map { span("noise-\($0)", nil, "fs.stat", 4, 4.001) }))
        // Now the root turn span arrives: protected ancestors mid1 & mid2 must still link s1 to turn-protected.
        ingest(store, spans([span("root-turn", nil, "try_run_sampling_request", 0.9, 3.1, turn: "turn-protected")]))
        let rate = store.codexTurn("turn-protected", responses: [counted(3.01, 100)])
        #expect(rate.requests == 1 && rate.seconds == 2.0,
                "unresolved stream ancestor chain must survive unrelated non-stream span eviction")
    }

    @Test func resentRecords() {
        // Review regressions: re-sent Codex records, and requests that look alike.
        let resend = TelemetryStore()
        let firstRequest = spans([span("d1", "dt", "responses_websocket.stream_request", 1, 3),
                                  span("dt", nil, "try_run_sampling_request", 0.9, 3.1, turn: "turn-dup")])
        ingest(resend, firstRequest)
        let single = [counted(3.01, 100)]
        var rate = resend.codexTurn("turn-dup", responses: single)
        #expect(rate.seconds == 2 && rate.requests == 1, "single request: 2 s, 1 request")
        ingest(resend, firstRequest)
        ingest(resend, firstRequest)
        rate = resend.codexTurn("turn-dup", responses: single)
        #expect(rate.seconds == 2 && rate.requests == 1 && rate.note == nil, "re-sent request record is not counted twice")
        let secondRequest = spans([span("d2", "dt2", "responses_websocket.stream_request", 4, 7),
                                   span("dt2", nil, "try_run_sampling_request", 3.9, 7.1, turn: "turn-dup")])
        let pair = [counted(3.01, 100), counted(7.01, 100)]
        #expect(resend.codexTurn("turn-dup", responses: pair).seconds == nil, "second response without its request is still partial")
        ingest(resend, secondRequest)
        rate = resend.codexTurn("turn-dup", responses: pair)
        #expect(rate.seconds == 5 && rate.requests == 2 && rate.note == nil, "two real requests with the same token count are both counted and summed")
        ingest(resend, secondRequest)
        ingest(resend, firstRequest)
        rate = resend.codexTurn("turn-dup", responses: pair)
        #expect(rate.seconds == 5 && rate.requests == 2, "late re-sends of both records change nothing")
    }

    @Test func spanTimesAsNumbersAndTurnDotID() {
        // OTLP/JSON may give the nanoseconds as numbers, and the turn as "turn.id".
        let store = TelemetryStore()
        let from = nano(1), to = nano(3)
        let request: [String: Any] = ["spanId": "n1", "parentSpanId": "np", "name": "x.stream_request",
                                      "startTimeUnixNano": from, "endTimeUnixNano": to, "attributes": [] as [Any]]
        let parent: [String: Any] = ["spanId": "np", "name": "run_turn", "startTimeUnixNano": from, "endTimeUnixNano": to,
                                     "attributes": [attr("turn.id", "turn-num")]]
        ingest(store, spans([request, parent]))
        #expect(store.codexTurn("turn-num", responses: [counted(3.01, 10)]).seconds == 2)
    }
}

// MARK: cache (model-rate-cache.json)

@Suite struct TelemetryCacheChecks {
    @Test func claudeCache() throws {
        let store = measuredClaudeStore()
        #expect(store.isDirty, "new telemetry marks the store for saving")
        let cache = scratch("model-rate-cache.json")
        try store.save(to: cache)
        let saved = String(decoding: try Data(contentsOf: cache), as: UTF8.self)
        #expect(!store.isDirty && saved.contains("req_a") && !saved.contains("example.com") && !saved.contains("user.") && !saved.contains("prompt"),
                "cache holds request ids and durations, nothing identifying")
        #expect(!FileManager.default.fileExists(atPath: cache.path + ".tmp"))
        let restored = TelemetryStore()
        #expect(restored.load(from: cache) && !restored.isDirty, "cache loads into a fresh store")
        #expect(near(restored.claudeTurn(requestIDs: ["req_a", "req_b"]).pureSeconds, 3.0) && restored.claudeTurn(requestIDs: ["req_other"]).seconds == nil,
                "Claude model rate is the same after a restart")
        #expect(restored.claudeRequests == store.claudeRequests)
    }

    @Test func codexCache() throws {
        let codex = measuredCodexStore()
        let waitCache = scratch("telemetry-codex-wait-cache.json")
        try Data(codex.export().utf8).write(to: waitCache)
        let waitRestored = TelemetryStore()
        #expect(waitRestored.load(from: waitCache) && near(waitRestored.codexTurn(turnID, responses: codexCounted).pureSeconds, 9.5495316, 1e-6),
                "Codex 생성 survives an overlay restart")
        let cache = scratch("model-rate-cache.json")
        try codex.save(to: cache)
        #expect(!cached(cache, "codexStreams", "pre"), "requests not tied to a turn (prewarm) are not saved as a turn's requests")
        let restored = TelemetryStore()
        restored.load(from: cache)
        let rate = restored.codexTurn(turnID, responses: codexCounted)
        #expect(rate.requests == 2 && near(rate.seconds, 11.8495316, 1e-6), "Codex model rate is the same after a restart")
        ingest(restored, spans([span("s2", "w2", "responses_websocket.stream_request", 7.8, 16.7351818)]))
        #expect(near(restored.codexTurn(turnID, responses: codexCounted).seconds, 11.8495316, 1e-6), "records re-sent after a restart are still counted once")
        restored.load(from: cache)
        #expect(restored.codexTurn(turnID, responses: codexCounted).requests == 2, "loading the same cache twice changes nothing")
    }

    @Test func midTurnRestart() throws {
        // Restart in the middle of a turn: its requests do not know their turn yet and must still survive.
        let midTurn = TelemetryStore()
        ingest(midTurn, spans([span("m1", "mw", "responses_websocket.stream_request", 1, 3), span("mw", "mt", "stream_request", 0.99, 1)]))
        let cache = scratch("telemetry-midturn-cache.json")
        try midTurn.save(to: cache)
        let restored = TelemetryStore()
        restored.load(from: cache)
        #expect(cached(cache, "codexPending", "m1") && restored.codexTurn("turn-mid", responses: [counted(3.01, 100)]).seconds == nil,
                "request of a running turn is cached without a turn")
        ingest(restored, spans([span("mt", nil, "try_run_sampling_request", 0.9, 3.1, turn: "turn-mid")]))
        let rate = restored.codexTurn("turn-mid", responses: [counted(3.01, 100)])
        #expect(rate.seconds == 2 && rate.requests == 1, "and is counted once the turn's span arrives after the restart")
        try restored.save(to: cache)
        #expect(cached(cache, "codexStreams", "m1") && !cached(cache, "codexPending", "m1"), "then it moves to the turn's saved requests")
    }

    @Test func olderAndDamagedCaches() throws {
        let older = scratch("older.json")
        try Data(#"{"version":1,"claude":[],"codexStreams":[["a","turn-old",2000],["b","turn-old",3000]],"codexCompletions":[["c",1,5,"k"]]}"#.utf8)
            .write(to: older)
        let store = TelemetryStore()
        let rate = store.load(from: older) ? store.codexTurn("turn-old", responses: [counted(1, 10), counted(2, 20)]) : .empty
        #expect(rate.seconds == 5 && rate.requests == 2, "entries cached before end times were kept still rate a turn when the counts agree")
        #expect(rate.pureNote == "첫 토큰 대기 계측 없음")
        #expect(store.codexTurn("turn-old", responses: [counted(1, 10)]).seconds == nil, "and stay empty when they do not")
        #expect(store.codexTurn("turn-old", responses: [counted(1, 10)]).note == "계측 일부 누락 (요청 2 · 응답 1)")
        let broken = scratch("model-rate-cache.json")
        try Data("{ broken".utf8).write(to: broken)
        #expect(!TelemetryStore().load(from: broken) && !TelemetryStore().load(from: URL(fileURLWithPath: broken.path + ".missing")),
                "damaged or missing cache just starts empty")
        // Another version is ignored, not an error; a version that is not a whole number is damage.
        try Data(#"{"version":2,"claude":[["x",1000]]}"#.utf8).write(to: broken)
        let otherVersion = TelemetryStore()
        #expect(otherVersion.load(from: broken) && otherVersion.claudeRequests == 0)
        try Data(#"{"version":"1"}"#.utf8).write(to: broken)
        #expect(!TelemetryStore().load(from: broken))
    }

    @Test func windowsCacheShape() throws {
        // A cache as the Windows overlay writes it (same rows; -1 = wait without an output count).
        let text = #"{"version":1,"claude":[["req_w",1500,500],["req_v",800]],"codexStreams":[["s","turn-w",2000,1759626003000]],"codexPending":[],"codexWaits":[[1759626003000,400,-1]]}"#
        let store = TelemetryStore()
        try store.importCache(text)
        #expect(store.claudeTurn(requestIDs: ["req_w"]).pureSeconds == 1.0 && store.claudeTurn(requestIDs: ["req_v"]).seconds == 0.8)
        let rate = store.codexTurn("turn-w", responses: [CountedResponse(at: Date(timeIntervalSince1970: 1759626003.1), output: 7)])
        #expect(rate.seconds == 2 && rate.pureSeconds == 1.6)
        // Round trip keeps every row.
        let again = TelemetryStore()
        try again.importCache(store.export())
        #expect(again.export() == store.export())
    }

    @Test func defaultCachePath() {
        #expect(TelemetryStore.defaultCacheURL.path.hasSuffix("Library/Application Support/TokenOverlay/model-rate-cache.json"))
    }

    @Test func saveFailurePreservesDirtyUntilSaveSucceeds() throws {
        let store = measuredClaudeStore()
        #expect(store.isDirty)
        // Pure export() must not clear dirty before a disk write succeeds.
        _ = store.export()
        #expect(store.isDirty, "export() alone does not clear isDirty")

        // Saving where the parent path is a regular file must fail and keep isDirty == true.
        let blocker = scratch("blocker")
        try Data("not-a-dir".utf8).write(to: blocker)
        let badPath = blocker.appendingPathComponent("model-rate-cache.json")
        #expect(throws: (any Error).self) { try store.save(to: badPath) }
        #expect(store.isDirty, "failed save keeps isDirty so the next tick or shutdown retries")

        // Saving over an existing directory fails on rename() and must also preserve isDirty and remove .tmp.
        let dirTarget = scratch("existing-dir")
        try FileManager.default.createDirectory(at: dirTarget, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try store.save(to: dirTarget) }
        #expect(store.isDirty)
        #expect(!FileManager.default.fileExists(atPath: dirTarget.path + ".tmp"))

        // Subsequent save to a valid path succeeds and clears isDirty.
        let goodPath = scratch("recovered-cache.json")
        try store.save(to: goodPath)
        #expect(!store.isDirty)
        let reloaded = TelemetryStore()
        #expect(reloaded.load(from: goodPath) && reloaded.claudeRequests == store.claudeRequests)
    }

    @Test func saveUsesUniqueTempFileAndNeverDeletesExistingDotTmpDirectory() throws {
        let store = measuredClaudeStore()
        let folder = scratch("b6-dir-guard")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Pre-existing directory at "<cache>.tmp" must never be deleted on save success or failure.
        let cache = folder.appendingPathComponent("model-rate-cache.json")
        let dotTmpDir = URL(fileURLWithPath: cache.path + ".tmp")
        try FileManager.default.createDirectory(at: dotTmpDir, withIntermediateDirectories: true)
        let sentinel = dotTmpDir.appendingPathComponent("keep.txt")
        try Data("important".utf8).write(to: sentinel)

        try store.save(to: cache)
        #expect(FileManager.default.fileExists(atPath: sentinel.path), "existing .tmp directory must survive save()")
        let remainingTmps = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("model-rate-cache.json.") && $0 != "model-rate-cache.json.tmp" }
        #expect(remainingTmps.isEmpty)

        // Failed save (target is a directory) must clean up its own unique temp file without touching an existing .tmp directory.
        let dirTarget = folder.appendingPathComponent("target-dir")
        let dirTargetDotTmp = URL(fileURLWithPath: dirTarget.path + ".tmp")
        try FileManager.default.createDirectory(at: dirTarget, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirTargetDotTmp, withIntermediateDirectories: true)
        let dirSentinel = dirTargetDotTmp.appendingPathComponent("keep2.txt")
        try Data("important2".utf8).write(to: dirSentinel)

        #expect(throws: (any Error).self) { try store.save(to: dirTarget) }
        #expect(FileManager.default.fileExists(atPath: dirSentinel.path), "failed save must never delete an existing .tmp directory")
        let leftover = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("target-dir.") && $0 != "target-dir.tmp" }
        #expect(leftover.isEmpty, "unique temp file created by save() is unlinked on failure")
    }
}

// MARK: receiver

private func post(_ port: Int, _ path: String, _ body: Data, type: String? = "application/json", encoding: String? = nil) async throws -> Int {
    var request = URLRequest(url: URL(string: TelemetryReceiver.endpoint(for: port) + path)!)
    request.httpMethod = "POST"
    request.httpBody = body
    if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
    if let encoding { request.setValue(encoding, forHTTPHeaderField: "Content-Encoding") }
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (_, response) = try await session.data(for: request)
    return (response as! HTTPURLResponse).statusCode
}

/// gzip made by the system's own gzip tool.
private func gzipped(_ data: Data) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    process.arguments = ["-c", "-n"]
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    input.fileHandleForWriting.write(data)
    try input.fileHandleForWriting.close()
    let result = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return result
}

/// Sends raw bytes over one TCP connection and returns everything the receiver answered until it closed.
private func rawExchange(_ port: Int, _ request: Data, closeAfter seconds: Double = 2) -> String {
    let socketFD = socket(AF_INET, SOCK_STREAM, 0)
    defer { Darwin.close(socketFD) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(port).bigEndian)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard connected == 0 else { return "" }
    var timeout = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
    setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    _ = request.withUnsafeBytes { send(socketFD, $0.baseAddress, request.count, 0) }
    var answer = Data()
    var chunk = [UInt8](repeating: 0, count: 65536)
    while true {
        let count = recv(socketFD, &chunk, chunk.count, 0)
        if count <= 0 { break }
        answer.append(contentsOf: chunk[0..<count])
    }
    return String(decoding: answer, as: UTF8.self)
}

@Suite(.serialized) struct TelemetryReceiverChecks {
    @Test func endToEnd() async throws {
        let received = TelemetryStore()
        let receiver = TelemetryReceiver(store: received, port: 43917)
        defer { receiver.stop() }
        #expect(receiver.start(), "loopback receiver starts")
        // Bound to the loopback address only, not to every interface.
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-nP", "-a", "-p", String(ProcessInfo.processInfo.processIdentifier), "-iTCP:43917", "-sTCP:LISTEN"]
        let listing = Pipe()
        lsof.standardOutput = listing
        try lsof.run()
        let listed = String(decoding: listing.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        lsof.waitUntilExit()
        #expect(listed.contains("127.0.0.1:43917") && !listed.contains("*:43917"), "listens on 127.0.0.1 only")
        #expect(try await post(43917, "/v1/traces", spans([claudeRequest("req_http", 2000, ttft: 500)])) == 200, "trace export accepted")
        let rate = received.claudeTurn(requestIDs: ["req_http"])
        #expect(rate.seconds == 2 && rate.pureSeconds == 1.5, "exported request reaches the store")
        #expect(try await post(43917, "/v1/metrics", Data("{}".utf8)) == 404, "unneeded signal rejected")
        #expect(try await post(43917, "/v1/logs", Data("x".utf8), type: "application/x-protobuf") == 415, "non-JSON export rejected instead of misread")
        #expect(try await post(43917, "/v1/traces", Data("{}".utf8), type: "text/plain") == 415
                && TelemetryReceiver.isJSON("application/json; charset=utf-8") && !TelemetryReceiver.isJSON("text/plain; x=json"),
                "receiver: only application/json is taken, so a web page cannot post to it")
        #expect(try await post(43917, "/v1/logs", Data("{ broken".utf8)) == 400, "malformed body rejected")
        let second = TelemetryReceiver(store: TelemetryStore(), port: 43917)
        #expect(!second.start() && second.error != nil, "port already in use is reported, not silently moved")
        #expect(second.error?.hasPrefix("계측 수신 포트를 열 수 없음: ") == true)
        #expect(receiver.accepted == 1)
        #expect(!TelemetryReceiver.isJSON(nil) && TelemetryReceiver.isJSON(" Application/JSON "))
        #expect(TelemetryReceiver.endpoint(for: TelemetryReceiver.defaultPort) == "http://127.0.0.1:43189")
    }

    @Test func gzipChunkedAndKeepAlive() async throws {
        let received = TelemetryStore()
        let receiver = TelemetryReceiver(store: received, port: 43918)
        defer { receiver.stop() }
        #expect(receiver.start())
        // gzip from the system tool, through URLSession.
        let packed = try gzipped(spans([claudeRequest("req_gzip", 3000, ttft: 1000)]))
        #expect(try await post(43918, "/v1/traces", packed, encoding: "gzip") == 200)
        #expect(received.claudeTurn(requestIDs: ["req_gzip"]).seconds == 3)
        // Two gzip members one after another are one body.
        let whole = try gzipped(Data(#"{"resourceSpans":[{"scopeSpans":[{"spans":[{"name":"claude_code.llm_request","attributes":["#.utf8))
            + gzipped(Data(#"{"key":"request_id","value":{"stringValue":"req_two"}},{"key":"duration_ms","value":{"intValue":"700"}}]}]}]}]}"#.utf8))
        #expect(try await post(43918, "/v1/traces", whole, encoding: "gzip") == 200)
        #expect(received.claudeTurn(requestIDs: ["req_two"]).seconds == 0.7)
        // A damaged gzip body (CRC) is refused.
        var damaged = packed
        damaged[damaged.count - 6] ^= 0xFF
        #expect(try await post(43918, "/v1/traces", damaged, encoding: "gzip") == 400)

        // Chunked body, then a second request on the same connection, then one that asks to close.
        let first = spans([claudeRequest("req_chunk", 1200)])
        let half = first.count / 2
        var raw = Data("POST /v1/traces HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        raw += Data(String(half, radix: 16).utf8) + Data("\r\n".utf8) + first.prefix(half) + Data("\r\n".utf8)
        raw += Data(String(first.count - half, radix: 16).utf8) + Data(";ext=1\r\n".utf8) + first.suffix(from: half) + Data("\r\n0\r\n\r\n".utf8)
        let next = spans([claudeRequest("req_kept", 1300)])
        raw += Data("POST /v1/traces?x=1 HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: \(next.count)\r\nConnection: close\r\n\r\n".utf8) + next
        let answer = rawExchange(43918, raw)
        #expect(answer.components(separatedBy: "HTTP/1.1 200 OK").count == 3)
        #expect(answer.hasSuffix("{}"))
        #expect(received.claudeTurn(requestIDs: ["req_chunk"]).seconds == 1.2 && received.claudeTurn(requestIDs: ["req_kept"]).seconds == 1.3)

        // Expect: 100-continue is answered before the body.
        let body = spans([claudeRequest("req_continue", 1400)])
        let expecting = Data("POST /v1/logs HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nExpect: 100-continue\r\nConnection: close\r\n\r\n".utf8) + body
        let continued = rawExchange(43918, expecting)
        #expect(continued.hasPrefix("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK"))
        // Spans sent to /v1/logs are still read (the store looks at what the body holds, as on Windows).
        #expect(received.claudeTurn(requestIDs: ["req_continue"]).seconds == 1.4)

        // Too large, GET, garbage request line.
        let tooLarge = rawExchange(43918, Data("POST /v1/traces HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: 40000000\r\n\r\n".utf8))
        #expect(tooLarge.hasPrefix("HTTP/1.1 413"))
        #expect(rawExchange(43918, Data("GET /v1/traces HTTP/1.1\r\n\r\n".utf8)).hasPrefix("HTTP/1.1 404"))
        #expect(rawExchange(43918, Data("nonsense\r\n\r\n".utf8)).hasPrefix("HTTP/1.1 400"))
        #expect(rawExchange(43918, Data("POST /v1/traces HTTP/1.1\r\nContent-Type: application/json\r\n\r\n".utf8)).hasPrefix("HTTP/1.1 411"))
    }

    @Test func gzipLimit() throws {
        let zeros = try gzipped(Data(count: 2 * 1024 * 1024))
        #expect(throws: TelemetryGzip.Failure.tooLarge) { try TelemetryGzip.decompress(zeros, limit: 1024 * 1024) }
        #expect(try TelemetryGzip.decompress(zeros, limit: 4 * 1024 * 1024).count == 2 * 1024 * 1024)
        #expect(throws: TelemetryGzip.Failure.invalid) { try TelemetryGzip.decompress(Data("not gzip".utf8), limit: 100) }
        #expect(throws: TelemetryGzip.Failure.invalid) { try TelemetryGzip.decompress(zeros.prefix(zeros.count - 4), limit: 4 * 1024 * 1024) }
    }

    @Test func jsonDepthAndText() throws {
        // JsonDocument refuses nesting deeper than 64; numbers keep their text.
        let deep = String(repeating: "[", count: 65) + String(repeating: "]", count: 65)
        #expect(throws: (any Error).self) { try TelemetryJSON.parse(Data(deep.utf8)) }
        let ok = String(repeating: "[", count: 64) + String(repeating: "]", count: 64)
        #expect(throws: Never.self) { try TelemetryJSON.parse(Data(ok.utf8)) }
        let parsed = try TelemetryJSON.parse(Data(#"{"a":1759626003914349800,"b":"é😀"}"#.utf8))
        if case .number(let raw)? = parsed["a"] { #expect(raw == "1759626003914349800") } else { Issue.record("number lost") }
        #expect(parsed["b"]?.stringValue == "é😀")
        #expect(throws: (any Error).self) { try TelemetryJSON.parse(Data(#"{"a":1,}"#.utf8)) }
        #expect(throws: Never.self) { try TelemetryJSON.parseLenient("{ // note\n \"a\": 1, /* x */ }") }
    }

    @Test func bufferCompactsKeepAliveTraffic() {
        // Exact full drains reset startIndex to 0 immediately.
        var exact = TelemetryBuffer()
        let chunk = Data(repeating: 0x41, count: 16 * 1024)
        for _ in 0..<200 {
            exact.append(chunk)
            exact.removePrefix(256)
            exact.removePrefix(chunk.count - 256)
        }
        #expect(exact.isEmpty && exact.startIndex == 0, "full drain releases backing storage and resets startIndex")

        // Pipelined traffic that never reaches empty rebases once dead prefix passes compactThreshold.
        var pipelined = TelemetryBuffer()
        pipelined.append(Data("tail".utf8))
        for _ in 0..<20 {
            pipelined.append(chunk)
            pipelined.removePrefix(chunk.count)
        }
        #expect(pipelined.count == 4 && pipelined.startIndex < TelemetryBuffer.compactThreshold,
                "pipelined keep-alive traffic keeps dead prefix bounded")
        #expect(pipelined.data.elementsEqual(Data(repeating: 0x41, count: 4)))
    }

    @Test func chunkedDecoderLimitsAndOverflow() {
        // Huge hex chunk size that equals Int.max must return .tooLarge without overflowing body.count + size.
        var overflowBuf = TelemetryBuffer()
        overflowBuf.append(Data("1\r\na\r\n7fffffffffffffff\r\n".utf8))
        var overflowDecoder = TelemetryChunkedDecoder(bodyLimit: 1024, framingLimit: 1024)
        #expect(overflowDecoder.consume(from: &overflowBuf) == .tooLarge)

        // Hex larger than Int.max or signed hex must return .malformed.
        var u64Buf = TelemetryBuffer()
        u64Buf.append(Data("ffffffffffffffff\r\n".utf8))
        var u64Decoder = TelemetryChunkedDecoder(bodyLimit: 1024)
        #expect(u64Decoder.consume(from: &u64Buf) == .malformed)

        var signedBuf = TelemetryBuffer()
        signedBuf.append(Data("+5\r\nhello\r\n0\r\n\r\n".utf8))
        var signedDecoder = TelemetryChunkedDecoder(bodyLimit: 1024)
        #expect(signedDecoder.consume(from: &signedBuf) == .malformed)

        // Incremental byte-by-byte delivery across two chunks and a trailer.
        let wire = Data("5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\nX-Trailer: ok\r\n\r\n".utf8)
        var incBuf = TelemetryBuffer()
        var incDecoder = TelemetryChunkedDecoder(bodyLimit: 1024, framingLimit: 1024)
        var result = TelemetryChunkedDecoder.StepResult.incomplete
        for byte in wire {
            incBuf.append(Data([byte]))
            result = incDecoder.consume(from: &incBuf)
            if result != .incomplete { break }
        }
        #expect(result == .complete(Data("hello world".utf8)) && incBuf.isEmpty)

        // Unbounded chunk extension without CRLF hits framingLimit immediately.
        var extBuf = TelemetryBuffer()
        extBuf.append(Data(("1;" + String(repeating: "a", count: 100)).utf8))
        var extDecoder = TelemetryChunkedDecoder(bodyLimit: 1024, framingLimit: 64)
        #expect(extDecoder.consume(from: &extBuf) == .tooLarge)

        // Excessive trailers hit framingLimit.
        var trailerBuf = TelemetryBuffer()
        trailerBuf.append(Data(("0\r\n" + String(repeating: "X: 1234567890\r\n", count: 8) + "\r\n").utf8))
        var trailerDecoder = TelemetryChunkedDecoder(bodyLimit: 1024, framingLimit: 64)
        #expect(trailerDecoder.consume(from: &trailerBuf) == .tooLarge)
    }

    @Test func stopDrainsAndIsIdempotent() async throws {
        let store = TelemetryStore()
        let receiver = TelemetryReceiver(store: store, port: 43919)
        #expect(receiver.start())
        #expect(try await post(43919, "/v1/traces", spans([claudeRequest("req_drain", 1500, ttft: 500)])) == 200)
        // Synchronous stop drains listener and active connection queues before returning.
        receiver.stop()
        receiver.stop()
        #expect(receiver.accepted == 1)
        #expect(store.claudeTurn(requestIDs: ["req_drain"]).seconds == 1.5)
        let cache = scratch("drain-cache.json")
        try store.save(to: cache)
        let reloaded = TelemetryStore()
        #expect(reloaded.load(from: cache) && reloaded.claudeTurn(requestIDs: ["req_drain"]).seconds == 1.5)
    }
}

// MARK: settings wiring (pure: text in, text out)

private struct ClaudeFiles {
    var settings: String?
    var ownership: String?

    mutating func apply(_ change: TelemetrySetup.ClaudeChange) {
        if case .write(let text) = change.ownership { ownership = text }
        if let text = change.settings { settings = text }
        if case .delete = change.ownership { ownership = nil }
    }

    mutating func connect(_ endpoint: String) throws -> TelemetryLinkState {
        let change = try TelemetrySetup.connectClaude(settings: settings, ownership: ownership, endpoint: endpoint)
        apply(change)
        return change.state
    }

    mutating func disconnect(_ endpoint: String) throws -> TelemetryLinkState {
        let change = try TelemetrySetup.disconnectClaude(settings: settings, ownership: ownership, endpoint: endpoint)
        apply(change)
        return change.state
    }

    func root() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data((settings ?? "{}").utf8)) as? [String: Any]) ?? [:]
    }

    func env() -> [String: String]? { root()["env"] as? [String: String] }

    func envKeys() -> [String] {
        // Order as written.
        guard let settings, case .object(let members)? = try? TelemetryJSON.parseLenient(settings),
              case .object(let env)? = members.first(where: { $0.key == "env" })?.value else { return [] }
        return env.map(\.key)
    }
}

@Suite struct TelemetrySetupChecks {
    let endpoint = "http://127.0.0.1:43189"

    @Test func claudeConnectDisconnect() throws {
        var files = ClaudeFiles(settings: "{\n  \"autoUpdatesChannel\": \"latest\",\n  \"env\": { \"MY_VAR\": \"keep\" }\n}\n")
        #expect(try TelemetrySetup.claudeState(settings: files.settings, endpoint: endpoint) == .off, "Claude: off before connecting")
        #expect(!TelemetrySetup.isClaudeTelemetrySet(settings: files.settings, endpoint: endpoint))
        #expect(try files.connect(endpoint) == .on, "Claude: connect adds the exporter keys")
        #expect(TelemetrySetup.isClaudeTelemetrySet(settings: files.settings, endpoint: endpoint))
        let enabled = files.root()
        #expect(enabled["autoUpdatesChannel"] as? String == "latest" && files.env()?["MY_VAR"] == "keep"
                && files.env()?["OTEL_LOG_USER_PROMPTS"] == "0", "Claude: other settings kept, prompt logging off")
        #expect(files.envKeys().first == "MY_VAR" && files.envKeys().count == 13, "existing key stays first, the twelve follow")
        #expect(files.settings?.hasSuffix("}\n") == true && files.settings?.contains("\n  \"env\": {\n    \"MY_VAR\": \"keep\",") == true,
                "written indented with a trailing newline")
        #expect(try files.disconnect(endpoint) == .off, "Claude: disconnect")
        #expect(files.envKeys() == ["MY_VAR"], "Claude: only the added keys are removed")
        #expect(files.ownership == nil, "ownership record removed with the keys")

        var foreign = ClaudeFiles(settings: "{ \"env\": { \"OTEL_EXPORTER_OTLP_ENDPOINT\": \"http://collector.example:4318\" } }")
        let before = foreign.settings
        #expect(try foreign.connect(endpoint) == .conflict && foreign.settings == before && foreign.ownership == nil,
                "Claude: existing exporter is not overwritten")
        #expect(try TelemetrySetup.claudeState(settings: nil, endpoint: endpoint, appInstalled: false) == .appMissing, "missing app is not created")
        let missing = try TelemetrySetup.connectClaude(settings: nil, ownership: nil, endpoint: endpoint, appInstalled: false)
        #expect(missing.settings == nil && missing.ownership == .keep && missing.state == .appMissing)
    }

    @Test func claudeKeysThatWereThereBefore() throws {
        var pre = ClaudeFiles(settings: "{ \"env\": { \"OTEL_LOG_USER_PROMPTS\": \"0\", \"MY_VAR\": \"keep\" } }")
        #expect(try pre.connect(endpoint) == .on, "pre-existing key: connect")
        let record = try JSONSerialization.jsonObject(with: Data(pre.ownership!.utf8)) as! [String: Any]
        let added = record["added"] as! [String: String]
        #expect(added.count == 11 && added["OTEL_LOG_USER_PROMPTS"] == nil, "only the 11 keys actually added are recorded as ours")
        #expect(record["endpoint"] as? String == endpoint && record["createdEnv"] as? Bool == false)
        // The record is a file, so a later run of the program (a restart) disconnects from it.
        #expect(try pre.disconnect(endpoint) == .off, "pre-existing key: disconnect after restart")
        #expect(pre.env()?.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } == ["MY_VAR=keep", "OTEL_LOG_USER_PROMPTS=0"],
                "key that existed before connecting survives disconnecting")
        #expect(pre.ownership == nil, "ownership record removed with the keys")

        var edited = ClaudeFiles(settings: "{ \"theme\": \"dark\" }")
        _ = try edited.connect(endpoint)
        edited.settings = edited.settings!.replacingOccurrences(of: "\"OTEL_LOGS_EXPORT_INTERVAL\": \"1000\"",
                                                                with: "\"OTEL_LOGS_EXPORT_INTERVAL\": \"5000\"")
        _ = try edited.disconnect(endpoint)
        #expect(edited.env() == ["OTEL_LOGS_EXPORT_INTERVAL": "5000"], "value the user changed afterwards is kept; the rest is removed")

        var created = ClaudeFiles(settings: "{ \"theme\": \"dark\" }")
        _ = try created.connect(endpoint)
        _ = try created.disconnect(endpoint)
        #expect(created.root()["env"] == nil && created.root()["theme"] as? String == "dark", "env block created by connecting is removed again")

        var emptyEnv = ClaudeFiles(settings: "{ \"env\": {} }")
        _ = try emptyEnv.connect(endpoint)
        _ = try emptyEnv.disconnect(endpoint)
        #expect(emptyEnv.env() == [:], "env block that existed before is left in place")

        // No settings file yet: created with only the env block.
        var fresh = ClaudeFiles(settings: nil)
        #expect(try fresh.connect(endpoint) == .on && fresh.root().count == 1)
    }

    @Test func claudeLegacyConnection() throws {
        let legacyJSON = "{ \"env\": { " + TelemetrySetup.claudeEnvironment(endpoint: endpoint).map { "\"\($0.key)\": \"\($0.value)\"" }
            .joined(separator: ", ") + " } }"
        var legacy = ClaudeFiles(settings: legacyJSON)
        #expect(try TelemetrySetup.claudeState(settings: legacy.settings, endpoint: endpoint) == .on && legacy.connect(endpoint) == .on
                && legacy.ownership == nil, "connection made by an older build is not claimed as ours")
        #expect(try legacy.disconnect(endpoint) == .off, "older build's connection: disconnect")
        #expect(legacy.env()?.count == 11 && legacy.env()?["OTEL_EXPORTER_OTLP_ENDPOINT"] == nil && legacy.env()?["OTEL_LOG_USER_PROMPTS"] == "0",
                "without a record only this receiver's endpoint is removed; other keys are not guessed at")
        let before = legacy.settings
        #expect(try legacy.disconnect(endpoint) == .off && legacy.env()?.count == 11 && legacy.settings == before, "disconnecting again changes nothing")
    }

    @Test func claudeStateDetails() throws {
        // Numbers count as the same value (JsonValue.ToString); comments and trailing commas are allowed.
        let numeric = "{ // mine\n \"env\": { " + TelemetrySetup.claudeEnvironment(endpoint: endpoint).map {
            $0.value == "1" || $0.value == "0" || $0.value == "1000" ? "\"\($0.key)\": \($0.value)" : "\"\($0.key)\": \"\($0.value)\""
        }.joined(separator: ", ") + ", }, }"
        #expect(try TelemetrySetup.claudeState(settings: numeric, endpoint: endpoint) == .on)
        #expect(try TelemetrySetup.claudeState(settings: "{ \"env\": { \"OTEL_SERVICE_NAME\": \"x\" } }", endpoint: endpoint) == .conflict)
        #expect(try TelemetrySetup.claudeState(settings: "{ \"env\": { \"OTEL_SERVICE_NAME\": null } }", endpoint: endpoint) == .off)
        #expect(try TelemetrySetup.claudeState(settings: "{ \"env\": { \"CLAUDE_CODE_ENABLE_TELEMETRY\": \"0\" } }", endpoint: endpoint) == .conflict)
        #expect(try TelemetrySetup.claudeState(settings: "{ \"env\": \"x\" }", endpoint: endpoint) == .off)
        #expect(try TelemetrySetup.claudeState(settings: "  ", endpoint: endpoint) == .off)
        #expect(throws: TelemetrySetup.SettingsError.self) { try TelemetrySetup.claudeState(settings: "[1]", endpoint: endpoint) }
        #expect(throws: TelemetrySetup.SettingsError.self) { try TelemetrySetup.claudeState(settings: "null", endpoint: endpoint) }
        #expect(throws: TelemetrySetup.SettingsError.self) { try TelemetrySetup.claudeState(settings: "{ broken", endpoint: endpoint) }
        // Non-ASCII text is written as is.
        let korean = try TelemetrySetup.claudeSettingsWithTelemetry("{ \"name\": \"한글 \\\"따옴표\\\"\" }", endpoint: endpoint)
        #expect(korean?.contains("\"name\": \"한글 \\\"따옴표\\\"\"") == true)
        #expect(TelemetrySetup.claudeEnvironment().count == 12)
        #expect(TelemetrySetup.menuText(claude: .on, codex: .appMissing) == "모델 요청 속도 계측 · Claude 켜짐 · Codex 앱 없음")
        #expect(TelemetrySetup.menuText(claude: .conflict, codex: nil) == "모델 요청 속도 계측 · Claude 다른 설정 있음 · Codex 확인 못 함")
        #expect(TelemetrySetup.claudeOwnershipURL(settings: URL(fileURLWithPath: "/x/.claude/settings.json")).path
                == "/x/.claude/token-overlay.telemetry.json")
        #expect(TelemetrySetup.claudeSettingsURL(environment: ["CLAUDE_CONFIG_DIR": "/c"]).path == "/c/settings.json")
        #expect(TelemetrySetup.codexConfigURL(environment: ["CODEX_HOME": "/d"]).path == "/d/config.toml")
        #expect(TelemetrySetup.claudeSettingsURL(environment: [:]).path.hasSuffix("/.claude/settings.json"))
    }

    @Test func codexBlock() {
        let original = "model = \"gpt\"\r\n\r\n[features]\r\nfoo = true\r\n"
        let connected = TelemetrySetup.connectCodex(config: original, endpoint: endpoint)
        #expect(connected.state == .on, "Codex: connect appends a managed [otel] block")
        let withBlock = connected.config ?? ""
        #expect(withBlock.hasPrefix(original) && withBlock.contains("[otel]") && withBlock.contains("log_user_prompt = false")
                && withBlock.contains(endpoint + "/v1/traces") && !withBlock.contains("metrics_exporter"),
                "Codex: existing config kept; no prompt or metrics export")
        #expect(withBlock == original + "\r\n" + TelemetrySetup.codexBlock(endpoint: endpoint, newline: "\r\n"), "CRLF file: block in CRLF after one blank line")
        #expect(TelemetrySetup.isCodexTelemetrySet(config: withBlock, endpoint: endpoint))
        let twice = TelemetrySetup.connectCodex(config: withBlock, endpoint: endpoint)
        #expect(twice.state == .on && twice.config == nil && TelemetrySetup.codexConfigWithTelemetry(withBlock, endpoint: endpoint) == withBlock,
                "Codex: connecting twice changes nothing")
        let off = TelemetrySetup.disconnectCodex(config: withBlock, endpoint: endpoint)
        #expect(off.state == .off && off.config == original, "Codex: disconnect restores the file exactly")

        // Codex puts a table it adds later ahead of the closing marker comment, i.e. inside the block.
        let codexOwn = "[tui]\r\nscreen_reader_detection_done = true\r\n"
        let end = (withBlock as NSString).range(of: "# <<<", options: .backwards).location
        let inside = (withBlock as NSString).substring(to: end) + "\r\n" + codexOwn + (withBlock as NSString).substring(from: end)
        let kept = TelemetrySetup.disconnectCodex(config: inside, endpoint: endpoint)
        #expect(TelemetrySetup.codexState(config: inside, endpoint: endpoint) == .on && kept.state == .off && kept.config == original + "\r\n" + codexOwn,
                "Codex: disconnect keeps what Codex wrote inside the block, only the block's own lines go")

        let foreign = original + "[otel]\r\nexporter = \"none\"\r\n"
        let refused = TelemetrySetup.connectCodex(config: foreign, endpoint: endpoint)
        #expect(refused.state == .conflict && refused.config == nil && !TelemetrySetup.codexConfigWithTelemetry(foreign, endpoint: endpoint).contains("TokenOverlay"),
                "Codex: existing [otel] section is not overwritten")
    }

    @Test func codexDetails() {
        // LF file without a final newline; no file at all; dotted otel keys; a block for another endpoint.
        let lf = TelemetrySetup.connectCodex(config: "a = 1", endpoint: endpoint).config
        #expect(lf == "a = 1\n\n" + TelemetrySetup.codexBlock(endpoint: endpoint))
        #expect(TelemetrySetup.disconnectCodex(config: lf, endpoint: endpoint).config == "a = 1\n")
        #expect(TelemetrySetup.connectCodex(config: nil, endpoint: endpoint).config == TelemetrySetup.codexBlock(endpoint: endpoint))
        #expect(TelemetrySetup.codexState(config: nil, endpoint: endpoint) == .off)
        #expect(TelemetrySetup.codexState(config: "x = 1", endpoint: endpoint, appInstalled: false) == .appMissing)
        #expect(TelemetrySetup.codexState(config: "otel.exporter = \"none\"\n", endpoint: endpoint) == .conflict)
        #expect(TelemetrySetup.codexState(config: "  [ otel.exporter ]\n", endpoint: endpoint) == .conflict)
        #expect(TelemetrySetup.codexState(config: "hotel = 1\n# otel = 2\n[hotel]\n", endpoint: endpoint) == .off)
        let other = TelemetrySetup.codexBlock(endpoint: "http://127.0.0.1:9999")
        #expect(TelemetrySetup.codexState(config: other, endpoint: endpoint) == .conflict)
        #expect(TelemetrySetup.disconnectCodex(config: other, endpoint: endpoint).config == nil)
        #expect(TelemetrySetup.disconnectCodex(config: "a = 1\n", endpoint: endpoint).config == nil)
    }
}
