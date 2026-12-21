import Foundation

/// Antigravity chats compacted before Gemini's cache goes cold (port of AntigravityCompactor.cs; user on Windows,
/// 2026-12-03: "식기 전에 압축되게", "직접 조작해도 됨", then "앱 내부 서버로 직접" and 10 minutes). Gemini's implicit cache is
/// best effort with no kept time; on the PC's chats a request after more than 20 quiet minutes read nothing from cache
/// (0 of 7), after 3–20 minutes 65–78% did. So a chat whose context is at least 300k, whose last turn ended in an
/// answer, with nothing still running and 10 quiet minutes, gets Antigravity's own /compact while its cache is likely
/// warm. Past 20 quiet minutes it is left alone (the cache is likely gone; a cold compaction was judged not worth it).
///
/// Sent the way the app's slash menu sends it: SendUserCascadeMessage carrying the compact command item, to
/// Antigravity's local language server (port and CSRF token from the newest daemon/hub_*.json, as AntigravityQuota
/// finds them; the token only ever goes in the header). No window is touched. A compaction ends in a checkpoint step
/// (type 23); a chat whose newest step is one has nothing to do. One try per chat per newest step.
///
/// The sending goes through `AntigravityCompactTransport`: the app passes `.localServer`, the checks a fake one.
/// Not thread-safe apart from `enabled`: scan from one queue.
public final class AntigravityCompactor {
    public static let at: Int64 = 300_000
    public static let quiet: TimeInterval = 10 * 60
    public static let late: TimeInterval = 20 * 60
    /// The app's scan cadence (Windows: a 1-minute timer whose first run is 40 s after start).
    public static let every: TimeInterval = 60
    public static let firstAfter: TimeInterval = 40
    static let idle = "CASCADE_RUN_STATUS_IDLE"
    static let method = "exa.language_server_pb.LanguageServerService/SendUserCascadeMessage"
    /// Windows' HttpClient timeout for the send.
    static let timeout: TimeInterval = 20
    static let historyRetention: TimeInterval = 24 * 60 * 60
    static let historyMaxEntries = 500

    /// What a chat's newest steps say: the newest step's index and type, when the chat last moved (Unix ms), and
    /// whether its last input was answered (a model request after it).
    public struct Tail: Equatable, Sendable {
        public var newestIndex: Int64
        public var newestType: Int
        public var lastAtMs: Int64
        public var answered: Bool
        public init(newestIndex: Int64, newestType: Int, lastAtMs: Int64, answered: Bool) {
            self.newestIndex = newestIndex; self.newestType = newestType; self.lastAtMs = lastAtMs; self.answered = answered
        }
    }

    /// One compaction sent (or tried): the chat's short id, its context, its quiet minutes and what came back.
    public struct Sent: Equatable, Sendable {
        public var conversation: String
        public var context: Int64
        public var quietMinutes: Double
        public var result: String
        public var at: Date
        public var line: String {
            "\(conversation) context \(context) quiet \(String(format: "%.1f", quietMinutes)) min → \(result)"
        }
    }

    private let home: String
    private let transport: AntigravityCompactTransport
    private let logPath: String?
    private let lock = NSLock()
    private var on = true
    /// Per chat, its newest step when a compaction was sent: one try per quiet spell, a failed one is not repeated.
    var sent: [String: (newestIndex: Int64, at: Date)] = [:]
    /// Per chat, its newest step when "no server file" was logged: avoids log spam while allowing retry if the app starts.
    var noServerLogged: [String: (newestIndex: Int64, at: Date)] = [:]

    /// - Parameters:
    ///   - transport: what carries the request; the app passes `.localServer`, the checks a fake.
    ///   - logPath: a file each send appends one line to (no token, no text); nil writes nothing.
    public init(home: String? = nil, transport: AntigravityCompactTransport, logPath: String? = nil) {
        self.home = home ?? AntigravitySessionReader.defaultHome
        self.transport = transport
        self.logPath = logPath
    }

    /// The menu's switch (Windows settings AntigravityCompactEnabled, on by default); off, a scan reads and sends nothing.
    public var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return on }
        set { lock.lock(); on = newValue; lock.unlock() }
    }

    // MARK: rules

    /// The tail of a chat from its newest steps (newest first).
    public static func tail(_ newestFirst: [AntigravityStep]) -> Tail? {
        guard let newest = newestFirst.first else { return nil }
        var last: Int64 = 0
        var answered = false, seenInput = false
        for step in newestFirst {
            for field in [1, 6, 7, 8] {
                if let t = AntigravityProto.time(step.metadata, field), t > last { last = t }
            }
            if seenInput { continue }
            if step.type == AntigravitySteps.plannerResponse { answered = true }
            else if step.type == AntigravitySteps.userInput { seenInput = true }
        }
        return Tail(newestIndex: newest.index, newestType: newest.type, lastAtMs: last, answered: answered)
    }

    /// Whether a chat is due: idle with nothing left running, its last input answered, not already a checkpoint, its
    /// context at least 300k, and quiet for 10 to 20 minutes.
    public static func due(status: String?, notFullyIdle: Bool, tail: Tail, context: Int64, now: Date) -> Bool {
        guard status == idle, !notFullyIdle else { return false }
        guard tail.newestType != AntigravitySteps.checkpoint, tail.answered, tail.lastAtMs > 0, context >= at else { return false }
        let quietFor = now.timeIntervalSince(Date(timeIntervalSince1970: Double(tail.lastAtMs) / 1000))
        return quietFor >= quiet && quietFor < late
    }

    /// The request body, as the app's slash menu sends the compact command.
    public static func requestBody(_ conversationID: String) -> String {
        let id = (try? JSONSerialization.data(withJSONObject: [conversationID], options: []))
            .map { String(decoding: $0.dropFirst().dropLast(), as: UTF8.self) } ?? "\"\""
        return #"{"cascadeId":"# + id
            + #","items":[{"item":{"slashCommand":{"info":{"name":"compact","type":"SLASH_COMMAND_TYPE_SYSTEM","icon":"collapse_all"}}}}]}"#
    }

    /// The whole request for one chat to the server named by a hub file.
    public static func request(conversationID: String, port: Int, token: String) -> URLRequest? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/\(method)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = Data(requestBody(conversationID).utf8)
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(token, forHTTPHeaderField: "x-antigravity-csrf-token")
        return request
    }

    // MARK: scan

    /// One pass over the recent app chats; sends the compact command to each one due. Returns what was sent.
    @discardableResult
    public func scan(now: Date = Date()) -> [Sent] {
        guard enabled else { return [] }
        defer { pruneHistory(now: now) }
        var done: [Sent] = []
        for candidate in candidates(now: now) {
            guard enabled else { break }
            // The context (a read of the newest gen row, up to a few MB) only once all else says due.
            guard let chat = readChat(candidate.id, worth: {
                Self.due(status: candidate.status, notFullyIdle: candidate.notFullyIdle, tail: $0, context: .max, now: now)
            }), Self.due(status: candidate.status, notFullyIdle: candidate.notFullyIdle, tail: chat.tail, context: chat.context, now: now)
            else { continue }
            if sent[candidate.id]?.newestIndex == chat.tail.newestIndex { continue }
            guard enabled else { break }
            let quietMinutes = now.timeIntervalSince(Date(timeIntervalSince1970: Double(chat.tail.lastAtMs) / 1000)) / 60
            guard let hub = AntigravityQuota.hub(home: home) else {
                if noServerLogged[candidate.id]?.newestIndex != chat.tail.newestIndex {
                    noServerLogged[candidate.id] = (chat.tail.newestIndex, now)
                    let entry = Sent(conversation: Self.short(candidate.id), context: chat.context, quietMinutes: quietMinutes, result: "no server file", at: now)
                    done.append(entry)
                    log(entry)
                }
                continue
            }
            sent[candidate.id] = (chat.tail.newestIndex, now)
            noServerLogged.removeValue(forKey: candidate.id)
            let result = send(candidate.id, hub: hub)
            let entry = Sent(conversation: Self.short(candidate.id), context: chat.context, quietMinutes: quietMinutes, result: result, at: now)
            done.append(entry)
            log(entry)
        }
        return done
    }

    func pruneHistory(now: Date) {
        Self.prune(&sent, now: now)
        Self.prune(&noServerLogged, now: now)
    }

    private static func prune(_ map: inout [String: (newestIndex: Int64, at: Date)], now: Date) {
        map = map.filter { now.timeIntervalSince($0.value.at) <= historyRetention }
        guard map.count > historyMaxEntries else { return }
        let excess = map.count - historyMaxEntries
        let oldest = map.sorted { $0.value.at < $1.value.at }.prefix(excess)
        for (key, _) in oldest { map.removeValue(forKey: key) }
    }

    static func short(_ id: String) -> String { id.count > 8 ? String(id.prefix(8)) : id }

    /// App chats (not the CLI's, not sub-agents') that changed within the last half hour. When the summary's time is
    /// missing or zero (this Mac's Antigravity 2.38 wrote 0001-01-01 for its CLI chats), the chat file's own write
    /// time stands in; the steps' times still decide.
    private func candidates(now: Date) -> [(id: String, status: String?, notFullyIdle: Bool)] {
        let summaries = AppPaths.join(home, "conversation_summaries.db")
        guard AppPaths.isFile(summaries), let db = AppSQLite.openReadOnly(summaries) else { return [] }
        var found: [(id: String, status: String?, notFullyIdle: Bool)] = []
        db.query("select conversation_id, status, not_fully_idle, last_modified_time from conversation_summaries"
                 + " where source <> ?1 and agent_name = '' and coalesce(parent_conversation_id, '') = ''",
                 [.text(AntigravitySessionReader.cliSource)]) { row in
            guard let id = row.text(0), !id.isEmpty else { return }
            let changed = row.text(3).flatMap(Self.summaryTime) ?? fileTime(id)
            guard let changed, now.timeIntervalSince(changed) <= Self.late + Self.quiet else { return }
            found.append((id, row.text(1), (row.long(2) ?? 0) != 0))
        }
        return found
    }

    private func fileTime(_ id: String) -> Date? {
        let resolved = AppSQLite.resolvedPath(AppPaths.join(home, "conversations", id + ".db"))
        return [AppFileStamp.of(resolved), AppFileStamp.of(resolved + "-wal")].compactMap { $0?.modified }.max()
    }

    private static let timePattern = try! NSRegularExpression(
        pattern: #"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?\s*(Z|[+-]\d{2}:?\d{2})?$"#)

    /// The summary's datetime as Antigravity writes it ("2026-12-03 00:16:05.123+09:00", RFC 3339 too); nil for an
    /// unreadable or zero (year 1) time.
    static func summaryTime(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let m = timePattern.firstMatch(in: trimmed, range: range) else { return nil }
        func part(_ i: Int) -> String? { Range(m.range(at: i), in: trimmed).map { String(trimmed[$0]) } }
        func number(_ i: Int) -> Int { part(i).flatMap { Int($0) } ?? 0 }
        guard number(1) > 1 else { return nil }
        var components = DateComponents()
        components.year = number(1); components.month = number(2); components.day = number(3)
        components.hour = number(4); components.minute = number(5); components.second = number(6)
        var offset = 0
        if let zone = part(8), zone != "Z" {
            let digits = zone.dropFirst().filter(\.isNumber)
            let hours = Int(digits.prefix(2)) ?? 0, minutes = Int(digits.dropFirst(2)) ?? 0
            offset = (hours * 3600 + minutes * 60) * (zone.hasPrefix("-") ? -1 : 1)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let base = calendar.date(from: components) else { return nil }
        let fraction = part(7).map { Double("0." + $0) ?? 0 } ?? 0
        return base.addingTimeInterval(fraction - Double(offset))
    }

    /// A chat's newest steps and its context: Antigravity's own count from the newest gen row (what the ring shows),
    /// or the last request's input and cache when that row has none.
    /// A chat's tail and context, read whatever it says (PaseoCompactor reads the agy CLI's chats through a compactor whose
    /// home is the CLI's store; nothing is sent from there).
    public func readChat(_ id: String) -> (tail: Tail, context: Int64)? { readChat(id) { _ in true } }

    private func readChat(_ id: String, worth: (Tail) -> Bool) -> (tail: Tail, context: Int64)? {
        let database = AppPaths.join(home, "conversations", id + ".db")
        guard AppPaths.isFile(database), let db = AppSQLite.openReadOnly(database) else { return nil }
        var steps: [AntigravityStep] = []
        guard db.query("select idx, step_type, metadata from steps order by idx desc limit 250", row: { row in
            steps.append(AntigravityStep(index: row.long(0) ?? 0, type: Int(row.long(1) ?? 0), metadata: row.blob(2)))
        }) else { return nil }
        if !steps.isEmpty, !steps.contains(where: { $0.type == AntigravitySteps.userInput || $0.type == AntigravitySteps.plannerResponse }) {
            let oldestIdx = steps.last!.index
            db.query("select idx, step_type, metadata from steps where idx < ?1 and step_type in (?2, ?3) order by idx desc limit 1",
                     [.int(oldestIdx), .int(Int64(AntigravitySteps.userInput)), .int(Int64(AntigravitySteps.plannerResponse))]) { row in
                steps.append(AntigravityStep(index: row.long(0) ?? 0, type: Int(row.long(1) ?? 0), metadata: row.blob(2)))
            }
        }
        guard let tail = Self.tail(steps), worth(tail) else { return nil }
        var context: Int64 = 0
        db.query("select data from gen_metadata order by idx desc limit 1") { context = AntigravitySessionReader.contextIn($0.blob(0)) ?? 0 }
        if context <= 0, let last = steps.first(where: { $0.type == AntigravitySteps.plannerResponse }) {
            let usage = AntigravityProto.field(last.metadata, 9)
            context = (AntigravityProto.number(usage, 2) ?? 0) + (AntigravityProto.number(usage, 4) ?? 0)
                + (AntigravityProto.number(usage, 5) ?? 0)
        }
        return (tail, context)
    }

    /// The compact command to the local server; what came back (status code or the failure's kind), never the token.
    private func send(_ conversationID: String, hub: (port: Int, token: String)) -> String {
        guard let request = Self.request(conversationID: conversationID, port: hub.port, token: hub.token) else { return "bad port" }
        return transport.send(request)
    }

    private func log(_ entry: Sent) {
        guard let logPath else { return }
        let stamp = ISO8601DateFormatter().string(from: entry.at)
        let data = Data((stamp + " " + entry.line + "\n").utf8)
        AppPaths.appendLog(data, to: logPath)
    }
}

/// What carries the compact request. `send` blocks until an answer or the timeout and returns "HTTP <code>" or the
/// failure's kind.
public protocol AntigravityCompactTransport {
    func send(_ request: URLRequest) -> String
}

/// The real one: one POST to Antigravity's server on 127.0.0.1. Only the app uses it; the checks never do.
public struct AntigravityLocalServer: AntigravityCompactTransport {
    public init() {}

    public func send(_ request: URLRequest) -> String {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let done = DispatchSemaphore(value: 0)
        var result = "no answer"
        session.dataTask(with: request) { _, response, error in
            if let http = response as? HTTPURLResponse { result = "HTTP \(http.statusCode)" }
            else if let error = error as? URLError { result = "URLError \(error.code.rawValue)" }
            else if error != nil { result = "error" }
            done.signal()
        }.resume()
        if done.wait(timeout: .now() + request.timeoutInterval + 5) == .timedOut { return "timed out" }
        return result
    }
}

extension AntigravityCompactTransport where Self == AntigravityLocalServer {
    public static var localServer: AntigravityLocalServer { AntigravityLocalServer() }
}
