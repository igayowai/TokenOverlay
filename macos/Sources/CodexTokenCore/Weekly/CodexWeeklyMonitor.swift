import Foundation

/// The Codex week split by where it was spent (Windows CodexWeeklyMonitor): the weekly readings in this Mac's Codex
/// logs (read-only; the first pass reads the last eight days, later passes only what was added), the readings asked
/// from Codex in between (through `api`, or handed in by the Mac's own reader with `note(_:at:)`), and the other
/// devices' readings and spend through the Drive folder. Call `update` off the main thread, about once a minute.
public final class CodexWeeklyMonitor: @unchecked Sendable {
    static let apiActive: TimeInterval = 55, apiIdle: TimeInterval = 10 * 60, apiBackoff: TimeInterval = 15 * 60, apiRetry: TimeInterval = 60
    static let activeWithin: Int64 = 3 * 60_000
    static let saveInterval: TimeInterval = 5 * 60
    static let kept: Int64 = 8 * 86_400_000

    private let roots: [URL]
    private let shareSource: (() -> DriveShare?)?
    private let api: ((Date) -> UsageApiResult)?
    private let store: URL?
    private let accounts: AccountBook?
    private let zone: TimeZone

    private let lock = NSLock()
    private var apiSamples: [CodexWeeklySample] = []
    private var apiNext = Date.distantPast
    private var wasActive = false
    private var apiEnabledValue = true
    private var userSet = false
    private var apiStatusValue = "대기"
    /// Reset credits the account can still use, from the last reading; nil = not known.
    private var resetCredits: Int?
    private var loaded = false
    private var dirty = false
    private var saved = Date.distantPast
    private let tail = LogTail(mark: "\"rate_limits\"")
    /// Keyed by time: an archived chat's log moves to another folder and is read again.
    private var samples: [Int64: CodexWeeklySample] = [:]
    private var footerValue: String?
    private var sharedTo: DriveShare?
    private var sharedLast: Int64 = -1
    private var sharedCount = -1
    private var scanSucceeded = false
    private var explicitAccountReset = false

    /// `roots`: `~/.codex/sessions` and `~/.codex/archived_sessions` on this Mac.
    public init(roots: [URL], share: (() -> DriveShare?)? = nil, api: ((Date) -> UsageApiResult)? = nil, store: URL? = nil,
                accounts: AccountBook? = nil, zone: TimeZone = .current) {
        self.roots = roots; self.shareSource = share; self.api = api; self.store = store; self.accounts = accounts; self.zone = zone
    }

    private func mine(_ ms: Int64) -> Bool { accounts?.isMine(AccountBook.codex, ms) ?? true }

    public var apiEnabled: Bool { lock.withLock { apiEnabledValue } }
    public var apiStatus: String { lock.withLock { apiEnabledValue ? apiStatusValue : "꺼짐 · 요청 기록에 남는 값만 사용" } }
    public func setApiEnabled(_ value: Bool) { lock.withLock { apiEnabledValue = value; userSet = true; dirty = true; apiNext = .distantPast } }
    public var apiSamplesNow: [CodexWeeklySample] { lock.withLock { apiSamples } }
    public private(set) var shareNote = "not read yet"
    /// The list's week lines (week, reset with the credits), or nil while no week is known.
    public var footer: String? { lock.withLock { footerValue } }
    /// The week of the account in use now.
    public private(set) var current: CodexWeek?

    /// A reading asked from Codex by the Mac's own reader at `at` (`weeklyPercent` and `resetMs` both, or a failure).
    public func note(_ result: UsageApiResult, at: Date) {
        lock.withLock {
            guard apiEnabledValue else { return }
            take(result, at: at, active: true)
        }
    }

    public func flush(_ now: Date = Date()) {
        lock.withLock {
            if !loaded {
                guard dirty else { return }
                load()
            }
            save(now, force: true)
        }
    }

    /// Opt-in FSEvents watcher for the Codex session folders (disabled by default for unit tests).
    public func enableFSEvents() { lock.withLock { tail.enableFSEvents(roots: roots) } }

    public func stopFSEvents() { lock.withLock { tail.stopFSEvents() } }

    /// Resets account-scoped readings and allows the next `update` to clear any stale own Drive share file.
    public func resetForAccountSwitch() {
        lock.withLock {
            load()
            apiSamples.removeAll()
            resetCredits = nil
            current = nil
            footerValue = nil
            sharedCount = -1
            sharedLast = -1
            explicitAccountReset = true
            dirty = true
            save(Date(), force: true)
        }
    }

    public func update(_ now: Date) {
        lock.withLock { updateLocked(now) }
    }

    private func updateLocked(_ now: Date) {
        load()
        let nowMs = now.milliseconds, oldest = nowMs - Self.kept
        // A file that went quiet drops its read position; written again, it is read from the start.
        scanSucceeded = tail.scan(roots: roots, since: Date(milliseconds: oldest), forgetQuiet: true) { line in
            if let sample = CodexWeeklyMath.parseLine(line) { samples[sample.atMs] = sample }
        }
        samples = samples.filter { $0.key >= oldest }
        let before = apiSamples.count
        apiSamples.removeAll { $0.atMs < oldest }
        if apiSamples.count != before { dirty = true }
        let all = samples.values.sorted { $0.atMs < $1.atMs }
        // Asked as often while anyone is using Codex here: the answer is for the account in use.
        askApi(now, all)
        let own = all.filter { mine($0.atMs) }
        var merged = [Int64: CodexWeeklySample]()
        for sample in own { merged[sample.atMs] = sample }
        for sample in apiSamples where mine(sample.atMs) && merged[sample.atMs] == nil { merged[sample.atMs] = sample }
        // The same time line where only this Mac's requests count as busy: this Mac's part alone.
        var alone = merged
        var mineShared = false
        var people: [String] = []
        // The user's other devices by shown name, each with its readings.
        var devices: [(name: String, samples: [CodexWeeklySample])] = []
        let share = shareSource?()
        if share !== sharedTo { sharedTo = share; sharedCount = -1; sharedLast = -1 }
        var note = share == nil ? "no share" : "wrote samples \(own.count) (last \(DriveShare.when(own.last?.atMs ?? 0)))"
        if let share {
            if let last = own.last {
                if own.count != sharedCount || last.atMs != sharedLast || explicitAccountReset {
                    // The spend goes in a list of its own: a version that reads only three numbers a sample keeps working.
                    if share.write("codex", ["device": share.device, "name": share.name, "samples": own.map { [$0.atMs, Int64($0.percent), $0.resetMs] },
                                             "tokens": own.filter { $0.weight > 0 }.map { [$0.atMs, Int64($0.weight.rounded(.toNearestOrEven))] }]) {
                        sharedCount = own.count; sharedLast = last.atMs; explicitAccountReset = false
                    }
                }
            } else if explicitAccountReset || (scanSucceeded && sharedCount > 0) {
                if share.hasOwnFile("codex") || sharedCount > 0 {
                    if share.write("codex", ["device": share.device, "name": share.name, "samples": [[Int64]](), "tokens": [[Int64]]()]) {
                        sharedCount = 0; sharedLast = 0; explicitAccountReset = false
                    }
                } else {
                    explicitAccountReset = false
                }
            }
            for file in share.readShared("codex", now: now) {
                // Another person's requests are theirs in both time lines; the user's other devices are "me" in the
                // first and each their own in the second (one merged into this Mac is this Mac there).
                var person = 0
                if let name = file.person {
                    if let i = people.firstIndex(where: { DriveShare.same($0, name) }) { person = i + 1 }
                    else { people.append(name); person = people.count }
                } else { mineShared = true }
                var apart: Int?
                if file.person == nil, let device = file.device {
                    if let i = devices.firstIndex(where: { DriveShare.same($0.name, device) }) { apart = i }
                    else { devices.append((device, [])); apart = devices.count - 1 }
                }
                var (read, lastRead) = (0, Int64(0))
                // What each request spent; NaN for a device whose version does not share it (split evenly then).
                var spent: [Int64: Double] = [:]
                let weighed = file.json["tokens"] != nil
                for row in DriveShare.rows(file.json, "tokens") where row.count == 2 && row[1] >= 0 { spent[row[0]] = Double(row[1]) }
                // Another device's numbers: a percent and a reset within the week after the reading, or skipped.
                for row in DriveShare.rows(file.json, "samples") where row.count == 3 && row[0] >= oldest && row[0] <= nowMs + 3_600_000
                    && (0...100).contains(row[1]) && row[2] > row[0] && row[2] - row[0] <= 8 * 86_400_000 {
                    let weight = weighed ? spent[row[0]] ?? 0 : .nan
                    if merged[row[0]] == nil { merged[row[0]] = CodexWeeklySample(row[0], Int(row[1]), row[2], person: person, weight: weight) }
                    if let apart { devices[apart].samples.append(CodexWeeklySample(row[0], Int(row[1]), row[2], weight: weight)) }
                    else if alone[row[0]] == nil { alone[row[0]] = CodexWeeklySample(row[0], Int(row[1]), row[2], person: person, weight: weight) }
                    read += 1; lastRead = max(lastRead, row[0])
                }
                note += " | \(file.person.map { "@\($0) " } ?? "")\(DriveShare.label(file.json)): samples \(read) (last \(DriveShare.when(lastRead)))"
            }
        }
        shareNote = note
        var week = CodexWeeklyMath.week(merged.values.sorted { $0.atMs < $1.atMs }, now: now, people: people.count)
        let named = devices.enumerated().sorted { a, b in
            let x = a.element.samples.map(\.atMs).max() ?? 0, y = b.element.samples.map(\.atMs).max() ?? 0
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        for (d, device) in named.enumerated() {
            for sample in device.samples where alone[sample.atMs] == nil {
                var moved = sample
                moved.person = people.count + 1 + d
                alone[sample.atMs] = moved
            }
        }
        if mineShared, let shared = week,
           let ownWeek = CodexWeeklyMath.week(alone.values.sorted { $0.atMs < $1.atMs }, now: now, people: people.count + named.count, devices: named.count) {
            let pcAlone = min(ownWeek.thisPc, shared.thisPc)
            let parted = Array((ownWeek.people ?? []).dropFirst(people.count))
            let start = shared.startMs
            week?.thisPcOnly = pcAlone
            week?.devices = WeeklySplit.deviceParts(mine: shared.thisPc, own: pcAlone, devices: named.enumerated().map { d, device in
                (name: device.name, credit: d < parted.count ? Double(parted[d]) : 0, busy: device.samples.contains { $0.atMs >= start })
            })
        }
        current = week
        footerValue = week.map { week in
            CodexWeeklyMath.line(week, names: mineShared ? share?.splitNames() : nil, people: people.isEmpty ? nil : people, zone: zone)
                + "\n" + WeeklyLines.resetLine(Date(milliseconds: week.resetMs), now: now, zone: zone) + creditsText
        }
        showOther(now)
        save(now, force: false)
    }

    private var creditsText: String { apiEnabledValue ? WeeklyLines.credits(resetCredits) : "" }

    /// While another account is in use the footer is its week: the readings logged and asked while it was in use.
    private func showOther(_ now: Date) {
        guard let book = accounts, !book.mineNow(AccountBook.codex), let other = book.current(AccountBook.codex) else { return }
        func theirs(_ ms: Int64) -> Bool { book.at(AccountBook.codex, ms)?.key == other.key }
        var theirsByTime = [Int64: CodexWeeklySample]()
        for sample in samples.values where theirs(sample.atMs) { theirsByTime[sample.atMs] = sample }
        for sample in apiSamples where theirs(sample.atMs) && theirsByTime[sample.atMs] == nil { theirsByTime[sample.atMs] = sample }
        current = CodexWeeklyMath.week(theirsByTime.values.sorted { $0.atMs < $1.atMs }, now: now)
        footerValue = current.map { week in
            WeeklySplit.named(other.name, CodexWeeklyMath.line(week, zone: zone)) + "\n"
                + WeeklyLines.resetLine(Date(milliseconds: week.resetMs), now: now, zone: zone) + creditsText
        } ?? WeeklySplit.unknown(other.name, app: "Codex")
    }

    private func askApi(_ now: Date, _ own: [CodexWeeklySample]) {
        guard let api, apiEnabledValue else { return }
        let active = (own.last?.atMs ?? .min) >= now.milliseconds - Self.activeWithin
        // Coming back from a pause: read at once, so what was spent elsewhere meanwhile is not mixed with this Mac's.
        let resumed = active && !wasActive
        wasActive = active
        if now < apiNext && !resumed { return }
        take(api(now), at: now, active: active)
    }

    private func take(_ result: UsageApiResult, at now: Date, active: Bool) {
        apiStatusValue = result.status
        if let percent = result.weeklyPercent, let reset = result.resetMs {
            resetCredits = result.resetCredits
            let sample = CodexWeeklySample(now.milliseconds, percent, reset, local: false)
            // Keeps the first and the last reading of every unchanged run: all that attribution needs.
            let n = apiSamples.count
            if n >= 2, apiSamples[n - 1].percent == percent, apiSamples[n - 2].percent == percent,
               apiSamples[n - 1].resetMs == reset, apiSamples[n - 2].resetMs == reset {
                apiSamples[n - 1] = sample
            } else {
                apiSamples.append(sample)
            }
            dirty = true
            apiNext = now.addingTimeInterval(active ? Self.apiActive : Self.apiIdle)
        } else {
            apiNext = now.addingTimeInterval(result.retryLater ? Self.apiBackoff : Self.apiRetry)
        }
    }

    // MARK: store (codex-weekly.json, as on Windows)

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let store, let root = ShareFiles.json(store.path) else { return }
        if let enabled = root["api"] as? Bool, !userSet { apiEnabledValue = enabled }
        let diskSamples = DriveShare.rows(root, "samples").filter { $0.count == 3 }
            .map { CodexWeeklySample($0[0], Int($0[1]), $0[2], local: false) }
        let combined = (diskSamples + apiSamples).enumerated()
            .sorted { ($0.element.atMs, $0.offset) < ($1.element.atMs, $1.offset) }
            .map(\.element)
        var mergedSamples: [CodexWeeklySample] = []
        for sample in combined {
            if let last = mergedSamples.last, last.atMs == sample.atMs {
                mergedSamples[mergedSamples.count - 1] = sample
            } else {
                let n = mergedSamples.count
                if n >= 2, mergedSamples[n - 1].percent == sample.percent, mergedSamples[n - 2].percent == sample.percent,
                   mergedSamples[n - 1].resetMs == sample.resetMs, mergedSamples[n - 2].resetMs == sample.resetMs {
                    mergedSamples[n - 1] = sample
                } else {
                    mergedSamples.append(sample)
                }
            }
        }
        apiSamples = mergedSamples
    }

    private func save(_ now: Date, force: Bool) {
        guard let store, force || (dirty && now.timeIntervalSince(saved) >= Self.saveInterval) else { return }
        let root: [String: Any] = ["version": 1, "api": apiEnabledValue, "samples": apiSamples.map { [$0.atMs, Int64($0.percent), $0.resetMs] }]
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
              (try? ShareFiles.writeWhole(data, to: store)) != nil else { return }
        dirty = false
        saved = now
    }
}
