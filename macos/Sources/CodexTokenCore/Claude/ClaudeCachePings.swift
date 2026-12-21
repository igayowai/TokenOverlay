import Foundation

/// One row of "Claude 캐시 세션" (Windows SessionRow, drawn in the Ctrl list under the capsule while Claude is in front
/// and the plugin runs in some session, and in the CachePingForm window). Buttons: 압축 (`canCompact`, "한 번 더" while
/// `arming`), 유지 toggle (`keeping`, `canKeep`), 핑 (`canPing`).
public struct ClaudeCacheSessionRow: Equatable, Sendable {
    public var id: String
    public var name: String
    /// "30분 남음 · 301K" or "캐시 만료 · 301K"; red when `soon`.
    public var left: String
    public var soon: Bool
    /// Grey state text ("12:40 자동 압축 예정", "핑 보내는 중…", …).
    public var state: String
    public var canPing: Bool
    public var keeping: Bool
    public var canKeep: Bool
    public var canCompact: Bool
    public var arming: Bool

    /// Windows SessionRow(Id, Name, Left, Soon, State, CanPing, Keeping, CanKeep, CanCompact, Arming).
    public init(id: String, name: String, left: String, soon: Bool, state: String, canPing: Bool, keeping: Bool = false,
                canKeep: Bool = false, canCompact: Bool = false, arming: Bool = false) {
        self.id = id; self.name = name; self.left = left; self.soon = soon; self.state = state; self.canPing = canPing
        self.keeping = keeping; self.canKeep = canKeep; self.canCompact = canCompact; self.arming = arming
    }
}

/// Port of the Windows CachePings (CachePingForm.cs): the pings and compactions asked for, by session, until each
/// session's plugin answers, and what each session's row says. The window and the Ctrl list share one.
/// Not thread-safe: use it from the main thread.
public final class ClaudeCachePings {
    public static let noneText = "핑할 세션 없음"
    public static let updateText = "새 버전 · /reload-plugins 치면 적용"
    public static let armText = "한 번 더 누르면 압축"
    /// Window hint (4 lines) and empty text, for whoever draws the rows.
    public static let hintText = "핑: 그 세션의 캐시를 한 번 읽어 1시간 더 살림 · 대화에는 안 남음\n유지: 켜 두면 만료 10분 전마다 확장이 알아서 핑 (켠 뒤 8시간 동안)\n그냥 두면: 만료 5분 전에 확장이 알아서 압축\n압축: 두 번 누르면 그 세션을 바로 압축 (답하는 중이면 끝난 뒤)"
    public static var emptyText: String { "지금 캐시가 살아 있는 큰 세션 없음 (\(ClaudeCacheWatch.largeContext / 1000)K 이상, 압축 안 한 세션만 보임)" }
    /// A first press of 압축 waits this long for the second.
    public static let armFor: TimeInterval = 5
    /// How long a manual ping waits for the plugin before saying it did not answer, and when a timed-out ask is forgotten.
    public static let pingTimeout: TimeInterval = 120
    public static let pingForgetAfter: TimeInterval = 150

    public struct RowText: Equatable, Sendable {
        public var left: String
        public var soon: Bool
        public var state: String
        public var canPing: Bool
        /// The 유지 switch is on (until then).
        public var keep: Date?
        public var canKeep: Bool
        public var canCompact: Bool
        public var arming: Bool
        public init(_ left: String, _ soon: Bool, _ state: String, _ canPing: Bool, keep: Date? = nil, canKeep: Bool = false,
                    canCompact: Bool = false, arming: Bool = false) {
            self.left = left; self.soon = soon; self.state = state; self.canPing = canPing; self.keep = keep
            self.canKeep = canKeep; self.canCompact = canCompact; self.arming = arming
        }
    }

    private var asked: [String: (request: String, at: Date)] = [:]
    private var compacts: [String: (request: String, at: Date)] = [:]
    private var armed: (id: String, at: Date)?
    public let bridgeFolder: URL
    /// Diagnostics lines (no titles, no paths).
    public var onLog: ((String) -> Void)?

    public init(bridgeFolder: URL = ClaudeCacheBridge.defaultFolder) { self.bridgeFolder = bridgeFolder }

    /// The rows for the sessions a scan found that are still to be shown (Windows OverlayContext.RefreshSessionRows).
    public func rows(_ sessions: [ClaudeCacheWatch.Session], now: Date) -> [ClaudeCacheSessionRow] {
        sessions.filter { $0.shown(now: now) }.map { s in
            let line = line(s, now: now)
            return ClaudeCacheSessionRow(id: s.id, name: s.name, left: line.left, soon: line.soon, state: line.state,
                                         canPing: line.canPing, keeping: line.keep != nil, canKeep: line.canKeep,
                                         canCompact: line.canCompact, arming: line.arming)
        }
    }

    public func line(_ s: ClaudeCacheWatch.Session, now: Date) -> RowText {
        // A row past its lapse is one whose compaction the plugin tried and the log never got.
        let lapsed = s.lapsesAt <= now
        let minutes = max(1, Int((s.lapsesAt.timeIntervalSince(now) / 60).rounded(.up)))
        let left = lapsed ? "캐시 만료 · \(s.context / 1000)K" : "\(minutes)분 남음 · \(s.context / 1000)K"
        let soon = lapsed || Double(minutes) <= ClaudeCacheWatch.warnMinutes
        let keep = ClaudeCacheWatch.keepUntil(sessionID: s.id, now: now, bridgeFolder: bridgeFolder)
        if lapsed {
            asked.removeValue(forKey: s.id)
        } else if let pending = asked[s.id], now.timeIntervalSince(pending.at) >= Self.pingForgetAfter {
            asked.removeValue(forKey: s.id)
        }
        guard s.partner, let b = s.bridge else {
            let state = s.compaction == .failed ? s.bridge.flatMap(Self.failed) ?? "확장 없음"
                : s.bridge == nil ? "확장 없음" : "확장이 멈춰 있음"
            return RowText(left, soon, state, false, keep: keep, canKeep: keep != nil)
        }
        let canKeep = keep != nil || b.code >= ClaudeCacheWatch.keepCodeNeeded
        var text = self.text(s, b, now: now, keep: keep, left: left, soon: soon)
        // A session keeps the plugin build it loaded until /reload-plugins is typed there, so an older one says so
        // whenever there is no ping to tell of, and always while 유지 waits on it.
        let recent = asked[s.id] != nil || (b.pingAt.map { now.timeIntervalSince($0) < 3600 } ?? false)
        if b.code < ClaudeCacheWatch.reloadHintCode && (!recent || keep != nil && b.code < ClaudeCacheWatch.keepCodeNeeded) {
            text.state = Self.updateText
        }
        var canCompact = b.code >= ClaudeCacheWatch.compactCodeNeeded
        if let compacting = compacting(s.id, b, now: now) {
            text.state = compacting.state
            canCompact = compacting.canAsk
        } else if s.compaction != .none {
            switch s.compaction {
            case .running: text.state = "압축 중…"
            case .checking: text.state = "압축 확인 중…"
            case .retrying: text.state = "압축 다시 시도 중…"
            default: text.state = Self.failed(b) ?? text.state
            }
            canCompact = canCompact && s.compaction == .failed
        }
        let arming = canCompact && armed.map { $0.id == s.id && now.timeIntervalSince($0.at) <= Self.armFor } == true
        if arming { text.state = Self.armText }
        text.canPing = text.canPing && !lapsed
        text.keep = keep
        text.canKeep = canKeep
        text.canCompact = canCompact
        text.arming = arming
        return text
    }

    private static func failed(_ b: ClaudeCacheBridge) -> String? {
        b.attempt.map { "\(clock($0.at)) 압축 실패" }
    }

    /// The 압축 asked for a session, as its plugin takes it up; forgotten after 10 minutes, or once the plugin reports
    /// an attempt for it (build 5 on).
    private func compacting(_ id: String, _ b: ClaudeCacheBridge, now: Date) -> (state: String, canAsk: Bool)? {
        guard let asked = compacts[id] else { return nil }
        if now.timeIntervalSince(asked.at) > 600 { compacts.removeValue(forKey: id); return nil }
        if b.compactHandled == asked.request && b.attempt != nil { compacts.removeValue(forKey: id); return nil }
        if b.compactHandled != asked.request {
            if b.busy { return ("답이 끝나면 압축", false) }
            // The plugin looks every 30 seconds; much longer means its session's process is not running it.
            return now.timeIntervalSince(asked.at) < 120 ? ("압축 요청함…", false) : ("확장이 답하지 않음", true)
        }
        return b.compactOK ? ("압축 중…", false) : ("압축 못 함", true)
    }

    /// 압축: a first press arms the row for 5 seconds, a second within them writes the request the session's plugin
    /// picks up. True when this press asked; a file error is thrown.
    @discardableResult
    public func compact(_ id: String, now: Date) throws -> Bool {
        guard let armed, armed.id == id, now.timeIntervalSince(armed.at) <= Self.armFor else {
            self.armed = (id, now)
            return false
        }
        self.armed = nil
        compacts[id] = (try ClaudeCacheWatch.requestCompact(sessionID: id, bridgeFolder: bridgeFolder), now)
        onLog?("compact asked")
        return true
    }

    private func text(_ s: ClaudeCacheWatch.Session, _ b: ClaudeCacheBridge, now: Date, keep: Date?, left: String,
                      soon: Bool) -> RowText {
        // While kept: what happened last (if within the hour), then when the next ping goes and until when.
        let tail = keep.map { " · 유지 ~\(Self.clock($0))" } ?? ""
        if let asked = asked[s.id] {
            let elapsed = now.timeIntervalSince(asked.at)
            let newerPingSucceeded = b.pingOK && (b.pingAt.map { $0 > asked.at } ?? false)
            let newerActivity = b.lastAt.map { $0 > asked.at } ?? false
            if b.handled == asked.request || newerPingSucceeded || newerActivity || elapsed >= Self.pingForgetAfter {
                self.asked.removeValue(forKey: s.id)
            } else if elapsed < Self.pingTimeout {
                return RowText(left, soon, "핑 보내는 중…", false)
            } else {
                return RowText(left, soon, "확장이 답하지 않음", true)
            }
        }
        if let at = b.pingAt, now.timeIntervalSince(at) < 3600 {
            let how = b.pingAuto ? "자동 핑" : "핑"
            let next = keep != nil ? " · 다음 \(Self.clock(s.lapsesAt.addingTimeInterval(-600)))" : ""
            if b.pingOK { return RowText(left, soon, "\(Self.clock(at)) \(how)함\(next)\(tail)", true) }
            return RowText(left, soon, "\(Self.clock(at)) \(how) 못 함 · \(Self.reason(b.pingReason))\(tail)", true)
        }
        if keep != nil { return RowText(left, soon, "\(Self.clock(s.lapsesAt.addingTimeInterval(-600))) 자동 핑 예정\(tail)", true) }
        return RowText(left, soon, "\(Self.clock(s.lapsesAt.addingTimeInterval(-300))) 자동 압축 예정", true)
    }

    public static func reason(_ reason: String?) -> String {
        switch reason {
        case "busy": return "작업 중이었음"
        case "cold": return "캐시가 이미 식었음"
        case "cache-missed": return "캐시를 못 읽음"
        case "nothing-to-fork": return "대화가 없음"
        default: return "응답 오류"
        }
    }

    /// Switches 유지 for the session (8 hours from now when on); a file error is thrown.
    public func keep(_ id: String, on: Bool, now: Date) throws {
        try ClaudeCacheWatch.setKeep(sessionID: id, on: on, now: now, bridgeFolder: bridgeFolder)
        onLog?(on ? "keep on" : "keep off")
    }

    /// 핑: writes the request the session's plugin picks up; a file error is thrown.
    public func ask(_ id: String, now: Date) throws {
        asked[id] = (try ClaudeCacheWatch.requestPing(sessionID: id, bridgeFolder: bridgeFolder), now)
        onLog?("ping asked")
    }

    /// "HH:mm" in local time (C# ToLocalTime().ToString("HH:mm")).
    public static func clock(_ date: Date) -> String { clockFormatter.string(from: date) }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "HH:mm"
        return f
    }()
}
