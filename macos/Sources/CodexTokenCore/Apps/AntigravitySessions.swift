import Darwin
import Foundation

// Antigravity desktop's own numbers (AntigravitySessions.cs): the conversation in front and its turns, read-only from
// ~/.gemini/antigravity. Only ids, times, token numbers and model ids come out, never a message's text.
// The conversation: the window title is its title, cut to 25 characters and "..." when longer; it is looked up in
// conversation_summaries.db (CLI and sub-agent conversations left out). Titles sharing that start are told apart by
// the time the user last viewed each (annotations/<id>.pbtxt, last_user_view_time).
// Its steps: conversations/<id>.db, table steps, each with a protobuf metadata blob. Step type 14 is the user's input,
// 15 a model request: metadata field 1 its start, 6 its first token, 7 its answer fully in, 8 done, 9 its usage
// {1 model enum, 2 input, 3 output (thinking included), 4 cache write, 5 cache read}. 23 is a compaction checkpoint.
// The ring: gen_metadata rows carry the request's model id (1.19) and Antigravity's context budget for it (1.9.10.4);
// the ring's count is 1.9.10.1 of the newest gen row (the context Antigravity's own popup shows).

/// The hand-rolled protobuf reader: the last occurrence of a field wins.
public enum AntigravityProto {
    struct Field { var number: Int; var wire: Int; var value: UInt64; var start: Int; var length: Int }

    /// The next field of a message; nil at the end or on bytes that are not a message.
    static func next(_ b: [UInt8], _ i: inout Int) -> Field? {
        guard i < b.count, let key = varint(b, &i) else { return nil }
        let number = Int(truncatingIfNeeded: key >> 3), wire = Int(key & 7)
        guard number > 0 else { return nil }
        switch wire {
        case 0:
            guard let value = varint(b, &i) else { return nil }
            return Field(number: number, wire: 0, value: value, start: 0, length: 0)
        case 1:
            guard i + 8 <= b.count else { return nil }
            i += 8
            return Field(number: number, wire: 1, value: 0, start: 0, length: 0)
        case 5:
            guard i + 4 <= b.count else { return nil }
            i += 4
            return Field(number: number, wire: 5, value: 0, start: 0, length: 0)
        case 2:
            guard let size = varint(b, &i), size <= UInt64(b.count - i) else { return nil }
            let start = i
            i += Int(size)
            return Field(number: number, wire: 2, value: 0, start: start, length: Int(size))
        default:
            return nil
        }
    }

    private static func varint(_ b: [UInt8], _ i: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while shift < 64 && i < b.count {
            let c = b[i]; i += 1
            value |= UInt64(c & 0x7F) << shift
            if c < 0x80 { return value }
            shift += 7
        }
        return nil
    }

    /// The last value of a varint field, or nil.
    public static func number(_ b: [UInt8], _ wanted: Int) -> Int64? {
        var found: Int64?
        var i = 0
        while let f = next(b, &i) {
            if f.number == wanted && f.wire == 0 { found = Int64(bitPattern: f.value) }
        }
        return found
    }

    /// The last value of a length-delimited field (a message, text or bytes), or empty.
    public static func field(_ b: [UInt8], _ wanted: Int) -> [UInt8] {
        var at: (Int, Int)?
        var i = 0
        while let f = next(b, &i) {
            if f.number == wanted && f.wire == 2 { at = (f.start, f.length) }
        }
        guard let (start, length) = at else { return [] }
        return Array(b[start..<(start + length)])
    }

    public static func nested(_ b: [UInt8], _ fields: Int...) -> [UInt8] {
        fields.reduce(b) { field($0, $1) }
    }

    /// A google.protobuf.Timestamp field {1 seconds, 2 nanos} in Unix milliseconds.
    public static func time(_ b: [UInt8], _ wanted: Int) -> Int64? {
        let t = field(b, wanted)
        guard !t.isEmpty, let seconds = number(t, 1), seconds > 0 else { return nil }
        return seconds &* 1000 &+ (number(t, 2) ?? 0) / 1_000_000
    }

    static func text(_ b: [UInt8]) -> String? { b.isEmpty ? nil : String(decoding: b, as: UTF8.self) }
}

public struct AntigravityStep: Equatable, Sendable {
    public var index: Int64
    public var type: Int
    public var metadata: [UInt8]
    public init(index: Int64, type: Int, metadata: [UInt8]) { self.index = index; self.type = type; self.metadata = metadata }
}

/// Model ids as Antigravity's model menu names them (Gemini 4 Neon / Argon / Hydrogen, Orchestrator (Neon) / (Argon),
/// Gemini 3.8 Flash, …). The orchestrator hands work to a flash worker; its requests go under the picked model's name.
public enum AntigravityModels {
    private static let grades: Set<String> = ["trial", "high", "low", "medium", "xhigh", "minimal", "tiered", "a"]
    private static let effortGrades: Set<String> = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra", "none"]

    public static func isWorker(_ id: String?) -> Bool { id?.contains("-worker") ?? false }

    /// Extracts a reasoning effort grade from the model's display label ("Gemini Neon (High)" → "high",
    /// "Orchestrator (Neon)" → nil), falling back to hyphen-separated tokens of its model id from the end
    /// ("gemini-4-hydrogen-tiered-high" → "high", "gemini-4-argon-trial" → nil).
    public static func effort(label: String?, id: String?) -> String? {
        if let label {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if let close = trimmed.lastIndex(of: ")"),
               let open = trimmed[..<close].lastIndex(of: "(") {
                let inner = trimmed[trimmed.index(after: open)..<close]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if effortGrades.contains(inner) {
                    return inner
                }
            }
        }
        if let id {
            let tokens = id.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "-", omittingEmptySubsequences: true)
            for token in tokens.reversed() {
                let lower = token.lowercased()
                if effortGrades.contains(lower) {
                    return lower
                }
            }
        }
        return nil
    }

    /// "gemini-4-argon-trial" → "Gemini 4 Argon", "gemini-3.5-flash-lite" → "Gemini 3.5 Flash Lite"; other makers' ids
    /// as the other capsules shorten them.
    public static func display(_ id: String?) -> String? {
        guard let id, !id.allSatisfy(\.isWhitespace) else { return nil }
        if id == "gemini-pro-orchestrator-g1-pro" { return "Orchestrator (Argon)" }
        if let range = id.range(of: "orchestrator-") {
            let name = String(id[range.upperBound...].split(separator: "-", omittingEmptySubsequences: false).first ?? "")
            return !name.isEmpty && name.allSatisfy(\.isLetter) ? "Orchestrator (\(AppText.upperFirst(name)))" : "Orchestrator"
        }
        if id.contains("orchestrator") { return "Orchestrator" }
        if isWorker(id) { return "Flash Worker" }
        let parts = id.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
        if parts.count >= 2, parts[0] == "gemini", let first = parts[1].first, AppText.isDigit(first) {
            let words = parts.dropFirst(2).prefix { !grades.contains($0) }.map(AppText.upperFirst)
            return words.isEmpty ? nil : "Gemini \(parts[1]) " + words.joined(separator: " ")
        }
        return AppText.shortModel(id)
    }

    /// The name each request's model enum shows under: its own, but a worker's is the conversation's latest other
    /// model (the orchestrator that sent it), so one turn reads as the picked model.
    public static func namer(_ steps: [AntigravityStep], id: @escaping (Int64) -> String?) -> (Int64) -> String? {
        var planner: String?
        for step in steps.sorted(by: { $0.index < $1.index }) where step.type == AntigravitySteps.plannerResponse {
            if let e = AntigravityProto.number(AntigravityProto.field(step.metadata, 9), 1), e > 0, let name = id(e), !isWorker(name) {
                planner = name
            }
        }
        return { e in
            guard let name = id(e) else { return nil }
            return display(isWorker(name) && planner != nil ? planner : name)
        }
    }
}

public enum AntigravitySteps {
    public static let userInput = 14, plannerResponse = 15
    /// A compaction checkpoint step (AntigravityCompactor.Checkpoint).
    public static let checkpoint = 23

    /// The steps as OpenCode rows. `running`: the conversation is still working, so its last turn has no end yet.
    public static func rows(_ steps: [AntigravityStep], running: Bool, model: (Int64) -> String?) -> [OpenCodeRow] {
        var rows: [OpenCodeRow] = []
        var seq: Int64 = 0
        var lastEnd: Int64?
        var open = false
        func idle(_ at: Int64) -> OpenCodeRow {
            seq += 1
            // Antigravity marks no outcome on a turn; a stopped one reads 완료 like a finished one.
            return OpenCodeRow(seq: seq, type: "idle", at: at, outcome: "succeeded")
        }
        for step in steps.sorted(by: { $0.index < $1.index }) {
            let m = step.metadata
            let created = AntigravityProto.time(m, 1)
            if step.type == userInput {
                // A new input ends the turn before it at its last step's end.
                if open, let end = lastEnd { rows.append(idle(end)) }
                let at = created ?? lastEnd ?? 0
                seq += 1
                rows.append(OpenCodeRow(seq: seq, type: "user", at: at))
                open = true
                lastEnd = at
                continue
            }
            if step.type == plannerResponse {
                let usage = AntigravityProto.field(m, 9)
                let first = AntigravityProto.time(m, 6)
                let completed = AntigravityProto.time(m, 7) ?? AntigravityProto.time(m, 8)
                let enumValue = AntigravityProto.number(usage, 1) ?? 0
                seq += 1
                rows.append(OpenCodeRow(seq: seq, type: "assistant", at: completed ?? created ?? lastEnd ?? 0, created: created,
                                        firstToken: first.flatMap { f in created == nil || f >= created! ? f : nil }, completed: completed,
                                        input: count(usage, 2), output: count(usage, 3), reasoning: 0, cacheRead: count(usage, 5),
                                        cacheWrite: count(usage, 4), provider: nil, model: enumValue > 0 ? model(enumValue) : nil,
                                        outcome: nil, streamed: completed))
                open = true
            }
            let done = AntigravityProto.time(m, 8) ?? AntigravityProto.time(m, 7) ?? AntigravityProto.time(m, 6) ?? created
            if let d = done, lastEnd == nil || d > lastEnd! { lastEnd = d }
        }
        if open && !running, let last = lastEnd { rows.append(idle(last)) }
        return rows
    }

    private static func count(_ usage: [UInt8], _ field: Int) -> Int64 {
        guard let n = AntigravityProto.number(usage, field), n > 0 else { return 0 }
        return n
    }

    /// The last request's model enum, for the ring's budget and name.
    public static func lastModel(_ steps: [AntigravityStep]) -> Int64? {
        var found: Int64?
        for step in steps.sorted(by: { $0.index < $1.index }) where step.type == plannerResponse {
            if let e = AntigravityProto.number(AntigravityProto.field(step.metadata, 9), 1), e > 0 { found = e }
        }
        return found
    }
}

/// The Antigravity capsule's reader. Call `read(windowTitle:)` on every foreground poll of an Antigravity window; an
/// unchanged conversation (database and WAL size and time, status) returns the cached capsule without a query.
public final class AntigravitySessionReader {
    public static let cliSource = "CORTEX_TRAJECTORY_SOURCE_CLI"
    public static let compactedText = "압축됨"
    /// Gen rows above this carry the whole prompt; they are left alone.
    static let smallGenRow: Int64 = 256 * 1024

    static let emptySummaryCacheTTL: TimeInterval = 2.0

    private struct ExactFileStamp: Equatable {
        var dev: dev_t
        var ino: ino_t
        var size: Int64
        var mtimeSec: Int
        var mtimeNsec: Int
        var ctimeSec: Int
        var ctimeNsec: Int

        static func of(_ path: String) -> ExactFileStamp? {
            var st = stat()
            guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
            return ExactFileStamp(
                dev: st.st_dev,
                ino: st.st_ino,
                size: Int64(st.st_size),
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec,
                ctimeSec: st.st_ctimespec.tv_sec,
                ctimeNsec: st.st_ctimespec.tv_nsec
            )
        }
    }

    private struct SummariesStamp: Equatable {
        var resolvedPath: String
        var db: ExactFileStamp
        var wal: ExactFileStamp?
    }

    private let home: String
    private let clock: () -> TimeInterval
    private var probe: (id: String, title: String, db: AppFileStamp, wal: AppFileStamp?, status: String)?
    private var cached: AppRead?
    private var summaryIDCache: (stamp: SummariesStamp, id: String, listedTitle: String?, status: String?, at: TimeInterval)?
    private var summaryTitleCache: (stamp: SummariesStamp, windowTitle: String, found: [(id: String, title: String, status: String)], at: TimeInterval)?
    private var summaryRecentCache: (stamp: SummariesStamp, found: (id: String, title: String, status: String)?, at: TimeInterval)?
    /// Test hook: number of times `conversation_summaries.db` was opened and queried.
    var summaryQueryCount = 0
    private var models: [Int64: (name: String?, effort: String?, budget: Int64)] = [:]
    private var genConversation: String?
    private var genRead: Int64 = -1
    private var genContext: (conversation: String?, idx: Int64, length: Int64, context: Int64) = (nil, 0, 0, 0)
    public private(set) var visibleTitle: String?

    public init(home: String? = nil) {
        self.home = home ?? Self.defaultHome
        self.clock = { ProcessInfo.processInfo.systemUptime }
    }

    init(home: String? = nil, clock: @escaping () -> TimeInterval) {
        self.home = home ?? Self.defaultHome
        self.clock = clock
    }

    public static var defaultHome: String { AppPaths.join(AppPaths.home, ".gemini", "antigravity") }

    /// The window's title as a conversation title; the app's own name alone (no conversation open) is none.
    public static func conversationTitle(_ windowTitle: String?) -> String? {
        guard let windowTitle, !windowTitle.allSatisfy(\.isWhitespace),
              windowTitle.trimmingCharacters(in: .whitespacesAndNewlines) != "Antigravity" else { return nil }
        return windowTitle
    }

    /// A title as the window shows it: the title alone, or (Antigravity 2.36+) "<title> - <more>", either way cut to
    /// 25 characters and "..." when longer. Lengths in UTF-16 units, as Windows compares them.
    public static func titleMatches(window: String, title: String) -> Bool {
        let t = Array(title.utf16), w = Array(window.utf16)
        if t.isEmpty { return false }
        if t == w { return true }
        let dots = Array("...".utf16), dash = Array(" - ".utf16)
        let cut = w.count > 3 && w.suffix(3).elementsEqual(dots)
        let shown = cut ? Array(w.dropLast(3)) : w
        if shown.isEmpty { return false }
        if cut && t.count > shown.count { return t.starts(with: shown) }
        if !shown.starts(with: t) { return false }
        let rest = Array(shown.dropFirst(t.count))
        return rest.starts(with: dash) || cut && (!rest.isEmpty ? dash.starts(with: rest) : shown.count >= 24)
    }

    /// The capsule for the window in front; `windowTitle` nil (no title readable): the app conversation modified last
    /// (Mac only).
    public func read(windowTitle: String?) -> AppRead {
        guard let windowTitle else { return readMostRecent() }
        let title = Self.conversationTitle(windowTitle)
        visibleTitle = title
        guard let title else { return .failed("현재 화면 대화 확인 대기") }
        return read(title: title)
    }

    private func summariesStamp(_ summaries: String) -> SummariesStamp? {
        let resolved = AppSQLite.resolvedPath(summaries)
        guard let dbStamp = ExactFileStamp.of(resolved) else {
            summaryIDCache = nil
            summaryTitleCache = nil
            summaryRecentCache = nil
            return nil
        }
        return SummariesStamp(resolvedPath: resolved, db: dbStamp, wal: ExactFileStamp.of(resolved + "-wal"))
    }

    public func read(title windowTitle: String) -> AppRead {
        let summaries = AppPaths.join(home, "conversation_summaries.db")
        guard let stamp = summariesStamp(summaries) else { return .failed("Antigravity 기록 파일 없음") }
        let nowTick = clock()
        var found: [(id: String, title: String, status: String)]
        if let cached = summaryTitleCache,
           cached.stamp == stamp,
           cached.windowTitle == windowTitle,
           (!cached.found.isEmpty || nowTick - cached.at < Self.emptySummaryCacheTTL) {
            found = cached.found
        } else {
            summaryTitleCache = nil
            guard let queried = conversations(summaries, windowTitle) else { return .failed("Antigravity 기록 읽기 대기") }
            summaryTitleCache = (stamp, windowTitle, queried, nowTick)
            found = queried
        }
        if found.count > 1 { found = newest(found) }
        guard found.count == 1 else {
            return .failed(found.isEmpty ? "현재 화면 제목과 일치하는 Antigravity 대화 없음" : "같은 제목의 Antigravity 대화가 여럿임")
        }
        return readConversation(found[0].id, title: found[0].title, status: found[0].status)
    }

    /// A conversation known by its id (Paseo names the agy CLI conversation it runs): its title and status from the
    /// summaries when they list it, else the caller's.
    public func read(id: String, title: String?, running: Bool) -> AppRead {
        var listedTitle: String?, status: String?
        let summaries = AppPaths.join(home, "conversation_summaries.db")
        if let stamp = summariesStamp(summaries) {
            let nowTick = clock()
            if let cached = summaryIDCache,
               cached.stamp == stamp,
               cached.id == id,
               (cached.listedTitle != nil || cached.status != nil || nowTick - cached.at < Self.emptySummaryCacheTTL) {
                listedTitle = cached.listedTitle
                status = cached.status
            } else {
                summaryIDCache = nil
                if let db = AppSQLite.openReadOnly(summaries) {
                    summaryQueryCount += 1
                    let done = db.query("select title, status from conversation_summaries where conversation_id = ?1", [.text(id)]) { row in
                        listedTitle = row.text(0); status = row.text(1)
                    }
                    if done {
                        summaryIDCache = (stamp, id, listedTitle, status, nowTick)
                    }
                }
            }
        }
        return readConversation(id, title: title ?? listedTitle ?? "", status: status ?? (running ? "CASCADE_RUN_STATUS_RUNNING" : ""))
    }

    private func readMostRecent() -> AppRead {
        let summaries = AppPaths.join(home, "conversation_summaries.db")
        guard let stamp = summariesStamp(summaries) else { visibleTitle = nil; return .failed("Antigravity 기록 파일 없음") }
        let nowTick = clock()
        let found: (id: String, title: String, status: String)?
        if let cached = summaryRecentCache,
           cached.stamp == stamp,
           (cached.found != nil || nowTick - cached.at < Self.emptySummaryCacheTTL) {
            found = cached.found
        } else {
            summaryRecentCache = nil
            guard let db = AppSQLite.openReadOnly(summaries) else { return .failed("Antigravity 기록 읽기 대기") }
            summaryQueryCount += 1
            var queried: (id: String, title: String, status: String)?
            let done = db.query("select conversation_id, title, status from conversation_summaries where title <> '' and source <> ?1"
                                + " and agent_name = '' and coalesce(parent_conversation_id, '') = '' order by last_modified_time desc limit 1",
                                [.text(Self.cliSource)]) { row in
                if let id = row.text(0), !id.isEmpty { queried = (id, row.text(1) ?? "", row.text(2) ?? "") }
            }
            guard done else { return .failed("Antigravity 기록 읽기 대기") }
            summaryRecentCache = (stamp, queried, nowTick)
            found = queried
        }
        guard let found else { visibleTitle = nil; return .failed("Antigravity 대화 없음") }
        visibleTitle = found.title
        return readConversation(found.id, title: found.title, status: found.status)
    }

    private func readConversation(_ id: String, title: String, status: String) -> AppRead {
        let database = AppPaths.join(home, "conversations", id + ".db")
        let resolved = AppSQLite.resolvedPath(database)
        guard let dbStamp = AppFileStamp.of(resolved) else { return .failed("Antigravity 대화 기록 파일 없음") }
        let walStamp = AppFileStamp.of(resolved + "-wal")
        if let probe, probe.id == id, probe.title == title, probe.db == dbStamp, probe.wal == walStamp, probe.status == status, let cached { return cached }

        var steps: [AntigravityStep] = []
        guard let db = AppSQLite.openReadOnly(database) else { return .failed("Antigravity 기록 읽기 대기") }
        guard db.query("select idx, step_type, metadata from steps", row: { row in
            steps.append(AntigravityStep(index: row.long(0) ?? 0, type: Int(row.long(1) ?? 0), metadata: row.blob(2)))
        }) else { return .failed("Antigravity 기록 읽기 대기") }
        readModels(db, id)
        let appContext = readContext(db, id)

        let running = ["CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_BUSY", "CASCADE_RUN_STATUS_CANCELING"].contains(status)
        let known = models
        let rows = AntigravitySteps.rows(steps, running: running, model: AntigravityModels.namer(steps) { known[$0]?.name ?? nil })
        let read = OpenCodeTurns.read(rows)
        let lastEnum = AntigravitySteps.lastModel(steps)
        let budget = lastEnum.flatMap { models[$0]?.budget } ?? 0
        let effort: String? = lastEnum.flatMap { models[$0]?.effort ?? nil }
        let context = appContext ?? read.context
        // Just compacted (by the overlay or by hand): the newest step is the checkpoint; "압축됨" takes the limit's line
        // until the chat moves on.
        let compacted = steps.max(by: { $0.index < $1.index })?.type == AntigravitySteps.checkpoint
        let note: String? = budget <= 0 ? nil
            : compacted ? AppText.ringNote(model: read.model, status: Self.compactedText, effort: effort)
            : AppText.ringNote(model: read.model, limit: budget, effort: effort)
        var capsule = AppRead.capsule(app: .antigravity, id: id, title: title, read: read,
                                      fill: budget > 0 && context > 0 ? Double(context) / Double(budget) : nil,
                                      ringNote: note, ringNoteDone: budget > 0 && compacted)
        if let normalizedEffort = AppText.normalizedEffort(effort) {
            capsule.turn?.reasoningEffort = normalizedEffort
        }
        let result = AppRead(id: id, capsule: capsule, error: nil, contextUsed: context, contextWindow: budget)
        cached = result
        probe = (id, title, dbStamp, walStamp, status)
        return result
    }

    /// App conversations whose title the window shows; nil when the summaries could not be read.
    private func conversations(_ summaries: String, _ windowTitle: String) -> [(id: String, title: String, status: String)]? {
        guard let db = AppSQLite.openReadOnly(summaries) else { return nil }
        summaryQueryCount += 1
        var found: [(id: String, title: String, status: String)] = []
        let done = db.query("select conversation_id, title, status from conversation_summaries where title <> '' and source <> ?1"
                            + " and agent_name = '' and coalesce(parent_conversation_id, '') = ''", [.text(Self.cliSource)]) { row in
            if let id = row.text(0), !id.isEmpty, let title = row.text(1), Self.titleMatches(window: windowTitle, title: title) {
                found.append((id, title, row.text(2) ?? ""))
            }
        }
        return done ? found : nil
    }

    /// Of conversations sharing the shown start, the one the user viewed last; all of them when that cannot tell.
    private func newest(_ found: [(id: String, title: String, status: String)]) -> [(id: String, title: String, status: String)] {
        let viewed = found.compactMap { f in viewedAt(f.id).map { (f, $0) } }.sorted { $0.1 > $1.1 }
        if let top = viewed.first, viewed.count == 1 || viewed[0].1 != viewed[1].1 { return [top.0] }
        return found
    }

    private func viewedAt(_ id: String) -> Int64? {
        let path = AppPaths.join(home, "annotations", id + ".pbtxt")
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return Self.viewedAtIn(String(decoding: data, as: UTF8.self))
    }

    private static let viewTime = try! NSRegularExpression(
        pattern: #"last_user_view_time\s*:?\s*\{\s*seconds\s*:\s*(\d+)(?:\s+nanos\s*:\s*(\d+))?"#)

    static func viewedAtIn(_ text: String) -> Int64? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = viewTime.firstMatch(in: text, range: range), let r1 = Range(m.range(at: 1), in: text),
              let seconds = Int64(text[r1]) else { return nil }
        var nanos: Int64 = 0
        if let r2 = Range(m.range(at: 2), in: text), let n = Int64(text[r2]) { nanos = n / 1_000_000 }
        return seconds &* 1000 &+ nanos
    }

    /// Model ids and context budgets from the gen rows not read yet (small ones only).
    private func readModels(_ db: AppSQLite, _ id: String) {
        if genConversation != id { genConversation = id; genRead = -1 }
        var newest = genRead
        db.query("select idx, data from gen_metadata where idx > ?1 and length(data) < ?2 order by idx",
                 [.int(genRead), .int(Self.smallGenRow)]) { row in
            newest = max(newest, row.long(0) ?? newest)
            if let model = Self.modelIn(row.blob(1)) { remember(model) }
        }
        genRead = newest
    }

    /// The newest gen row's context count; the row itself is read only when its index or length changed.
    /// Also extracts model metadata from the already-read newest row when `readModels` skipped it (≥256 KB).
    private func readContext(_ db: AppSQLite, _ id: String) -> Int64? {
        var idx: Int64 = -1, length: Int64 = 0
        db.query("select idx, length(data) from gen_metadata order by idx desc limit 1") { row in
            idx = row.long(0) ?? -1; length = row.long(1) ?? 0
        }
        if idx < 0 { return nil }
        if genContext.conversation != id || genContext.idx != idx || genContext.length != length {
            var context: Int64 = 0
            db.query("select data from gen_metadata where idx = ?1", [.int(idx)]) { row in
                let blob = row.blob(0)
                context = Self.contextIn(blob) ?? 0
                if let model = Self.modelIn(blob) { rememberIfMissing(model) }
            }
            genContext = (id, idx, length, context)
        }
        return genContext.context > 0 ? genContext.context : nil
    }

    /// A gen row's context count (1.9.10.1).
    public static func contextIn(_ data: [UInt8]) -> Int64? {
        guard let n = AntigravityProto.number(AntigravityProto.nested(AntigravityProto.field(data, 1), 9, 10), 1), n > 0 else { return nil }
        return n
    }

    func remember(_ model: (enumValue: Int64, name: String?, effort: String?, budget: Int64)) {
        let known = models[model.enumValue]
        let knownName: String? = known?.name ?? nil
        let knownEffort: String? = known?.effort ?? nil
        models[model.enumValue] = (model.name ?? knownName, model.effort ?? knownEffort, model.budget > 0 ? model.budget : known?.budget ?? 0)
    }

    private func rememberIfMissing(_ model: (enumValue: Int64, name: String?, effort: String?, budget: Int64)) {
        if let known = models[model.enumValue] {
            let knownName: String? = known.name
            let knownEffort: String? = known.effort
            models[model.enumValue] = (knownName ?? model.name, knownEffort ?? model.effort, known.budget > 0 ? known.budget : model.budget)
        } else {
            models[model.enumValue] = (model.name, model.effort, model.budget)
        }
    }

    /// A gen row's model: its enum (1.3), id (1.19), reasoning effort (from label 1.21 or id 1.19) and context budget (1.9.10.4).
    public static func modelIn(_ data: [UInt8]) -> (enumValue: Int64, name: String?, effort: String?, budget: Int64)? {
        let request = AntigravityProto.field(data, 1)
        guard let e = AntigravityProto.number(request, 3), e > 0 else { return nil }
        let name = AntigravityProto.text(AntigravityProto.field(request, 19))
        let validName = name.flatMap { !$0.isEmpty && $0.utf16.count <= 80 ? $0 : nil }
        let rawLabel = AntigravityProto.text(AntigravityProto.field(request, 21))
        let label = rawLabel.flatMap { !$0.isEmpty && $0.utf16.count <= 120 ? $0 : nil }
        let effort = AntigravityModels.effort(label: label, id: validName)
        let budget = AntigravityProto.number(AntigravityProto.nested(request, 9, 10), 4) ?? 0
        return (e, validName, effort, budget)
    }
}
