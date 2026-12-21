import Foundation

/// The Claude week split by where it was spent (Windows WeeklyUsageMonitor): reads the Claude app's usage record and
/// this Mac's session logs (both read-only), notes when the Claude window is in front, takes the usage API's readings
/// (asked here through `api`, or handed in by the Mac's own reader with `note(_:at:)`), shares the user's own minutes,
/// weights and readings through the Drive folder and reads the other devices' back. Keeps finished weeks, presence and
/// API readings in its own small file. Call `update` off the main thread, about every 30 s.
public final class WeeklyUsageMonitor: @unchecked Sendable {
    static let stale: Int64 = 7 * 86_400_000
    static let kept: Int64 = 9 * 86_400_000
    static let responsesKept: Int64 = 14 * 86_400_000
    static let saveInterval: TimeInterval = 5 * 60
    // The usage API is asked every two minutes while this Mac is using Claude, rarely while it is not, and left alone
    // for a while after a refusal (once a minute drew refusals with two devices on one account).
    static let apiActive: TimeInterval = 110, apiIdle: TimeInterval = 20 * 60, apiBackoff: TimeInterval = 15 * 60
    static let activeWithin: Int64 = 3 * 60_000
    static let renewRetry: TimeInterval = 30 * 60
    static let staleAfter: Int64 = 10 * 60_000
    static let loginWarning: Int64 = 3 * 86_400_000
    static let minute: Int64 = 60_000
    public static let codeOtherStatus = "Claude Code가 다른 계정 · 앱의 15분 기록만 사용"

    private let historyFiles: () -> [URL]
    private let projects: URL
    private let store: URL?
    private let api: ((Date) -> UsageApiResult)?
    /// The Mac's own reader hands the API's readings in (`note`); the week then says when they go stale.
    private let apiFed: Bool
    private let renew: ((Date) -> (attempted: Bool, renewed: Bool, note: String?))?
    private let loginEnd: (() -> Int64?)?
    private let shareSource: (() -> DriveShare?)?
    private let accounts: AccountBook?
    private let zone: TimeZone

    private let lock = NSLock()
    private var sharedTo: DriveShare?
    private var sharedKey: [Int64] = []
    private var sharedReadings: [WeeklySample] = []
    private var scanSucceeded = false
    private var explicitAccountReset = false
    private var storedAccountKey: String?
    private let tail = LogTail(mark: "\"usage\"")
    private var responses: [String: WeeklyActivity] = [:]
    private var presence = Set<Int64>()
    private var allPresence: [Int64] = []
    private var apiSamples: [WeeklySample] = []
    private var storedWeeks: [WeeklyWindow] = []
    private var history: [(at: Int64, org: String?, percent: Int)] = []
    private var loaded = false
    private var dirty = false
    private var saved = Date.distantPast
    private var apiNext = Date.distantPast
    private var renewNext = Date.distantPast
    private var renewNote: String?
    private var wasActive = false
    private var latestResponseMs: Int64 = 0
    private var apiEnabledValue = true
    private var userSet = false
    private var apiStatusValue = "대기"
    private var codeWasOther = false
    private var lineValue: String?
    private var resetMs: Int64 = 0
    private var resetLineValue: String?
    private var staleLineValue: String?

    public init(historyFiles: @escaping () -> [URL], projects: URL, store: URL?, api: ((Date) -> UsageApiResult)? = nil, apiFed: Bool = false,
                renew: ((Date) -> (attempted: Bool, renewed: Bool, note: String?))? = nil, share: (() -> DriveShare?)? = nil,
                loginEnd: (() -> Int64?)? = nil, accounts: AccountBook? = nil, zone: TimeZone = .current) {
        self.historyFiles = historyFiles; self.projects = projects; self.store = store; self.api = api; self.apiFed = apiFed
        self.renew = renew; self.shareSource = share; self.loginEnd = loginEnd; self.accounts = accounts; self.zone = zone
    }

    private var asksApi: Bool { api != nil || apiFed }
    private func mine(_ ms: Int64) -> Bool { accounts?.isMine(AccountBook.claude, ms) ?? true }

    /// The list's week line, or nil while nothing reliable is known.
    public var line: String? { lock.withLock { lineValue } }
    /// When the weekly limit starts over; nil until the usage API has reported it once.
    public var resetLine: String? { lock.withLock { lineValue == nil ? nil : resetLineValue } }
    /// While the usage API keeps failing (or in the login's last days, or with Claude Code on another account).
    public var staleLine: String? { lock.withLock { lineValue == nil ? nil : staleLineValue } }
    /// The lines as the list's footer shows them.
    public var footer: String? {
        lock.withLock { lineValue.map { ([$0] + [resetLineValue, staleLineValue].compactMap { $0 }).joined(separator: "\n") } }
    }
    public private(set) var lastWindows: [WeeklyWindow] = []
    /// The running week of the account in use now, nil while no fresh reading says how far it is.
    public private(set) var current: WeeklyWindow?
    public var apiSamplesNow: [WeeklySample] { lock.withLock { apiSamples } }
    /// For bug reports: what the last pass wrote to the share and read from each other device there.
    public private(set) var shareNote = "not read yet"

    public var apiEnabled: Bool { lock.withLock { apiEnabledValue } }
    public var apiStatus: String {
        lock.withLock { !apiEnabledValue ? "꺼짐 · 앱의 15분 기록만 사용" : renewNote.map { apiStatusValue + " · " + $0 } ?? apiStatusValue }
    }
    public func setApiEnabled(_ value: Bool) {
        lock.withLock { apiEnabledValue = value; userSet = true; dirty = true; apiNext = .distantPast }
    }

    /// The Claude window is in front on this Mac right now (any tab): remembered to the minute.
    public func notePresence(_ now: Date) {
        lock.withLock { if presence.insert(now.milliseconds / Self.minute * Self.minute).inserted { dirty = true } }
    }

    /// A reading of the usage API made by the Mac's own reader at `at` (nil percent: it failed with `status`). Not
    /// counted while Claude Code is signed in to another account (its percent is that account's).
    public func note(_ result: UsageApiResult, at: Date) {
        lock.withLock {
            guard apiEnabledValue else { return }
            if accounts?.codeOther() != nil { codeWasOther = true; apiStatusValue = Self.codeOtherStatus; return }
            take(result, at: at, active: true)
        }
    }

    /// Writes what is not saved yet (the app quitting).
    public func flush(_ now: Date = Date()) {
        lock.withLock {
            if !loaded {
                guard dirty else { return }
                load()
            }
            save(now, force: true)
        }
    }

    /// Opt-in FSEvents watcher for the Claude projects folder (disabled by default for unit tests).
    public func enableFSEvents() { lock.withLock { tail.enableFSEvents(roots: [projects]) } }

    public func stopFSEvents() { lock.withLock { tail.stopFSEvents() } }

    /// Clears account-scoped readings and stored weeks on an account switch so account A's samples never leak into
    /// account B's calculation or Drive share.
    public func resetForAccountSwitch(accountKey: String?, now: Date = Date()) {
        lock.withLock {
            load()
            guard accountKey == nil || accountKey != storedAccountKey else { return }
            resetForAccountSwitchLocked(accountKey: accountKey, now: now)
        }
    }

    private func resetForAccountSwitchLocked(accountKey: String?, now: Date) {
        apiSamples.removeAll()
        storedWeeks.removeAll()
        sharedReadings.removeAll()
        lastWindows = []
        current = nil
        lineValue = nil
        resetMs = 0
        resetLineValue = nil
        staleLineValue = nil
        sharedKey = []
        explicitAccountReset = true
        storedAccountKey = accountKey
        dirty = true
        save(now, force: true)
    }

    public func update(_ now: Date) {
        lock.withLock {
            updateMine(now)
            showOther(now)
        }
    }

    // MARK: the user's own week

    private func updateMine(_ now: Date) {
        load()
        if let mineKey = accounts?.mineOf(AccountBook.claude)?.key {
            if let previous = storedAccountKey {
                if previous != mineKey {
                    resetForAccountSwitchLocked(accountKey: mineKey, now: now)
                }
            } else {
                storedAccountKey = mineKey
                dirty = true
            }
        }
        let nowMs = now.milliseconds
        presence = presence.filter { $0 >= nowMs - Self.kept }
        allPresence = presence.sorted()
        let presenceMine = allPresence.filter(mine)
        apiSamples.removeAll { $0.atMs < nowMs - Self.kept }
        // A week that ended over a week ago is already written down: its responses are no longer needed.
        let expired = nowMs - Self.responsesKept
        responses = responses.filter { $0.value.atMs >= expired }
        let fileSamples = readSamples()

        // Logs are only needed from the oldest week that is still running or not yet written down.
        let known = WeeklyUsageMath.merge(WeeklyUsageMath.merge(fileSamples, apiSamples), sharedReadings)
        if !known.isEmpty {
            let needed = WeeklyUsageMath.windows(known, []).filter { w in w.endMs == nil || !storedWeeks.contains { $0.startMs == w.startMs } }
                .map(\.startMs).min() ?? nowMs
            scan(since: Date(milliseconds: needed - WeeklyUsageMath.lagMs))
        } else {
            scan(since: Date(milliseconds: nowMs - Self.activeWithin))
        }

        let codeOther = accounts?.codeOther()
        askApi(now, presenceMine, codeOther: codeOther != nil)
        let ownSamples = WeeklyUsageMath.merge(fileSamples, apiSamples)
        let shared = share(now, presenceMine, ownSamples)
        sharedReadings = shared.readings
        // The other devices' readings fill in what this one did not see: before it joined, or while it was off.
        let samples = WeeklyUsageMath.merge(ownSamples, shared.readings)
        guard let last = samples.last, nowMs - last.atMs <= Self.stale else {
            lastWindows = []; current = nil; lineValue = nil; resetLineValue = nil; staleLineValue = nil
            save(now, force: false)
            return
        }
        let mineResponses = responsesMine()
        let computed = WeeklyUsageMath.windows(samples, mineResponses, presence: shared.seen, people: shared.people,
                                               ownWeights: shared.weights)
        // A finished week is written once, while its logs still exist, and never recomputed afterwards.
        let finished = computed.filter { w in w.endMs != nil && !storedWeeks.contains { $0.startMs == w.startMs } }
        if !finished.isEmpty { storedWeeks = (storedWeeks + finished).sorted { $0.startMs < $1.startMs } }
        save(now, force: !finished.isEmpty)
        var windows = computed.map { w in storedWeeks.first { $0.startMs == w.startMs } ?? w }
        // With other devices sharing, the running week once more with each of them a side of its own (after other
        // people): this Mac's part alone and each device's.
        if shared.others, let alone = WeeklyUsageMath.windows(samples, mineResponses, presence: presenceMine + shared.selfSeen,
                                                               people: (shared.people ?? []) + shared.devices.map(\.side),
                                                               ownWeights: shared.selfWeights).last {
            var running = windows[windows.count - 1]
            let own = min(alone.thisPc, running.thisPc)
            let credits = Array((alone.people ?? []).dropFirst(shared.people?.count ?? 0))
            let start = running.startMs
            let parts = WeeklySplit.deviceParts(mine: running.thisPc, own: own, devices: shared.devices.enumerated().map { i, device in
                (name: device.name, credit: i < credits.count ? Double(credits[i]) : 0, busy: device.side.seen.contains { $0 >= start })
            })
            running.thisPcOnly = own
            running.devices = parts
            windows[windows.count - 1] = running
        }
        lastWindows = windows
        current = windows.last
        lineValue = WeeklyUsageMath.line(windows[windows.count - 1], names: shared.others ? sharedTo?.splitNames() : nil,
                                         people: shared.peopleNames, zone: zone)
        resetLineValue = resetMs > 0 ? WeeklyLines.resetLine(Date(milliseconds: resetMs), now: now, zone: zone) : nil
        // Asked and refused for a while, with no newer reading from the app or another device.
        let failing = asksApi && apiEnabledValue && apiStatusValue != "정상" && apiStatusValue != "대기"
        staleLineValue = failing && nowMs - last.atMs > Self.staleAfter
            ? WeeklyLines.staleLine(last: Date(milliseconds: last.atMs), status: apiStatusValue, zone: zone) : nil
        // Otherwise, in the login's last three days, the same place says when it runs out.
        if staleLineValue == nil, asksApi, apiEnabledValue, let end = loginEnd?(), end > 0, end - nowMs <= Self.loginWarning {
            staleLineValue = WeeklyLines.loginLine(end: Date(milliseconds: end), now: now)
        }
        // Claude Code's login is someone else's: neither its failures nor its expiry are the user's.
        if let codeOther { staleLineValue = WeeklyUsageMath.codeOtherLine(codeOther.name) }
    }

    private struct SharedUse {
        var seen: [Int64], weights: [(atMs: Int64, weight: Double)], others: Bool, readings: [WeeklySample]
        var peopleNames: [String]?, people: [WeeklyParty]?
        var devices: [(name: String, side: WeeklyParty)], selfSeen: [Int64], selfWeights: [(atMs: Int64, weight: Double)]
    }

    /// Writes the minutes this Mac was using Claude, its weights and readings, for the user's other devices, and adds
    /// theirs: a rise while any of them was busy is then "me". Other people's devices are kept apart, one side each.
    private func share(_ now: Date, _ presence: [Int64], _ readings: [WeeklySample]) -> SharedUse {
        let share = shareSource?()
        if share !== sharedTo { sharedTo = share; sharedKey = [] }
        guard let share else {
            shareNote = "no share"
            return SharedUse(seen: presence, weights: [], others: false, readings: [], peopleNames: nil, people: nil,
                             devices: [], selfSeen: [], selfWeights: [])
        }
        let nowMs = now.milliseconds, oldest = nowMs - Self.kept
        // Only the user's own account goes to the share: another account's use on this Mac stays here.
        let used = responsesMine().filter { $0.tokens > 0 && $0.atMs >= oldest }
        let own = Array(Set(presence.map { $0 / Self.minute } + used.map { $0.atMs / Self.minute })).sorted()
        let ownWeights = Dictionary(grouping: used) { $0.atMs / Self.minute }.sorted { $0.key < $1.key }
            .map { [$0.key, Int64($0.value.reduce(0.0) { $0 + $1.weight }.rounded(.toNearestOrEven))] }.filter { $0[1] > 0 }
        var ownReadings: [WeeklySample] = []
        for reading in readings where reading.atMs >= oldest { WeeklyUsageMath.addCompressed(&ownReadings, reading) }
        let key = [Int64(own.count), own.last ?? 0, ownWeights.reduce(0) { $0 + $1[1] }, Int64(ownReadings.count), ownReadings.last?.atMs ?? 0]
        let hasOwn = !own.isEmpty || !ownReadings.isEmpty
        let allowClear = explicitAccountReset || (scanSucceeded && !sharedKey.isEmpty)
        let shouldClear = !hasOwn && allowClear && key != sharedKey && (share.hasOwnFile("claude") || !sharedKey.isEmpty)
        if (hasOwn && (key != sharedKey || explicitAccountReset)) || shouldClear {
            if share.write("claude", ["device": share.device, "name": share.name, "minutes": Self.runs(own), "weights": ownWeights,
                                      "readings": ownReadings.map { [$0.atMs, Int64($0.percent)] }]) {
                sharedKey = key
                explicitAccountReset = false
            }
        } else if !hasOwn && explicitAccountReset && !share.hasOwnFile("claude") && sharedKey.isEmpty {
            explicitAccountReset = false
        }
        var seen = presence
        var weights: [(atMs: Int64, weight: Double)] = []
        var others = false
        var sharedReadings: [WeeklySample] = []
        var people: [(name: String, seen: [Int64], weights: [(atMs: Int64, weight: Double)])] = []
        var devices: [(name: String, seen: [Int64], weights: [(atMs: Int64, weight: Double)])] = []
        var selfSeen: [Int64] = []
        var selfWeights: [(atMs: Int64, weight: Double)] = []
        var note = "wrote minutes \(own.count) · readings \(ownReadings.count) (last \(DriveShare.when(ownReadings.last?.atMs ?? 0)))"
        for file in share.readShared("claude", now: now) {
            var busy: [Int64] = [], spent: [(atMs: Int64, weight: Double)] = []
            if file.person == nil { others = true }
            var (minutes, weighed, read, lastRead) = (0, 0, 0, Int64(0))
            for run in DriveShare.rows(file.json, "minutes") where run.count == 2 && run[1] >= run[0] && run[1] - run[0] < 20_000 && run[1] * Self.minute >= oldest {
                for m in run[0]...run[1] { busy.append(m * Self.minute); minutes += 1 }
            }
            // [minute, weight]; an older overlay writes none, and its rises stay with this Mac as before.
            for row in DriveShare.rows(file.json, "weights") where row.count == 2 && row[0] * Self.minute >= oldest
                && row[0] * Self.minute <= nowMs + 60 * Self.minute && row[1] > 0 {
                spent.append((row[0] * Self.minute, Double(row[1]))); weighed += 1
            }
            // [ms, weekly percent]; an older overlay writes none.
            for row in DriveShare.rows(file.json, "readings") where row.count == 2 && row[0] >= oldest && row[0] <= nowMs + 60 * Self.minute
                && (0...100).contains(row[1]) {
                sharedReadings.append(WeeklySample(row[0], Int(row[1]))); read += 1; lastRead = max(lastRead, row[0])
            }
            if let person = file.person {
                if let i = people.firstIndex(where: { DriveShare.same($0.name, person) }) {
                    people[i].seen += busy; people[i].weights += spent
                } else { people.append((person, busy, spent)) }
            } else {
                seen += busy; weights += spent
                // One of the user's devices is also kept apart by name; one merged into this Mac goes with this Mac.
                if let device = file.device {
                    if let i = devices.firstIndex(where: { DriveShare.same($0.name, device) }) {
                        devices[i].seen += busy; devices[i].weights += spent
                    } else { devices.append((device, busy, spent)) }
                } else { selfSeen += busy; selfWeights += spent }
            }
            note += " | \(file.person.map { "@\($0) " } ?? "")\(DriveShare.label(file.json)): minutes \(minutes) · weights \(weighed) · readings \(read) (last \(DriveShare.when(lastRead)))"
        }
        shareNote = note
        people.sort { $0.name.lowercased() < $1.name.lowercased() }
        let byLastBusy = devices.enumerated().sorted { a, b in
            let x = a.element.seen.max() ?? 0, y = b.element.seen.max() ?? 0
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        return SharedUse(seen: seen, weights: weights, others: others, readings: WeeklyUsageMath.merge(sharedReadings, []),
                         peopleNames: people.isEmpty ? nil : people.map(\.name),
                         people: people.isEmpty ? nil : people.map { WeeklyParty(seen: $0.seen, weights: $0.weights) },
                         devices: byLastBusy.map { (name: $0.name, side: WeeklyParty(seen: $0.seen, weights: $0.weights)) },
                         selfSeen: selfSeen, selfWeights: selfWeights)
    }

    /// Sorted minutes → [first, last] runs.
    static func runs(_ minutes: [Int64]) -> [[Int64]] {
        var runs: [[Int64]] = []
        for minute in minutes {
            if let last = runs.last, last[1] + 1 == minute { runs[runs.count - 1][1] = minute }
            else if runs.last.map({ $0[1] != minute }) ?? true { runs.append([minute, minute]) }
        }
        return runs
    }

    // MARK: usage API

    private func askApi(_ now: Date, _ presence: [Int64], codeOther: Bool) {
        guard asksApi, apiEnabledValue else { return }
        // The API answers for Claude Code's sign-in: while that is another person's it is not asked (nor its token
        // renewed); back on the user's, it is asked at once.
        if codeOther { codeWasOther = true; apiStatusValue = Self.codeOtherStatus; return }
        if codeWasOther { codeWasOther = false; apiStatusValue = "대기"; apiNext = .distantPast }
        guard let api else { return }
        if let renew, now >= renewNext {
            let renewal = renew(now)
            if renewal.attempted {
                renewNote = renewal.note
                renewNext = now.addingTimeInterval(Self.renewRetry)
                if renewal.renewed { apiNext = .distantPast }
                dirty = true
            }
        }
        let since = now.milliseconds - Self.activeWithin
        let active = latestResponseMs >= since || (presence.last.map { $0 >= since } ?? false)
        // Coming back from a pause: read at once, so what was spent elsewhere meanwhile is not mixed with this Mac's.
        let resumed = active && !wasActive
        wasActive = active
        if now < apiNext && !(resumed && apiStatusValue == "정상") { return }
        take(api(now), at: now, active: active)
    }

    private func take(_ result: UsageApiResult, at now: Date, active: Bool) {
        apiStatusValue = result.status
        if let reset = result.resetMs, reset != resetMs { resetMs = reset; dirty = true }
        if let percent = result.weeklyPercent {
            WeeklyUsageMath.addCompressed(&apiSamples, WeeklySample(now.milliseconds, percent))
            dirty = true
            apiNext = now.addingTimeInterval(active ? Self.apiActive : Self.apiIdle)
        } else {
            apiNext = now.addingTimeInterval(result.retryLater ? Self.apiBackoff : Self.apiActive)
        }
    }

    // MARK: reading

    private func responsesMine() -> [WeeklyActivity] { responses.values.filter { mine($0.atMs) } }

    /// The app's usage record, the user's own organization's readings (with accounts known), else the latest one's.
    private func readSamples() -> [WeeklySample] {
        let fm = FileManager.default
        let file = historyFiles().filter { fm.fileExists(atPath: $0.path) }
            .max { (ShareFiles.modified($0.path) ?? .distantPast) < (ShareFiles.modified($1.path) ?? .distantPast) }
        guard let file, let data = fm.contents(atPath: file.path), let text = String(data: data, encoding: .utf8) else { history = []; return [] }
        history = WeeklyUsageMath.parseHistoryByOrg(text)
        guard let last = history.last else { return [] }
        var mineAccount = accounts?.mineOf(AccountBook.claude)
        if let accounts, var account = mineAccount, account.org == nil, let seen = last.org, accounts.mineNow(AccountBook.claude),
           accounts.at(AccountBook.claude, last.at)?.mine == true {
            accounts.note(AccountBook.claude, account.key, org: seen)
            account.org = seen
            mineAccount = account
        }
        let org = mineAccount?.org ?? last.org
        return history.filter { $0.org == org || ($0.org == nil && mineAccount?.org == nil) }.map { WeeklySample($0.at, $0.percent) }
    }

    /// While another account is in use the line is that account's week: the app's readings for organizations not the
    /// user's (the latest one's), and this Mac's minutes and responses while it was in use.
    private func showOther(_ now: Date) {
        guard let book = accounts, !book.mineNow(AccountBook.claude), let other = book.current(AccountBook.claude) else { return }
        func theirs(_ ms: Int64) -> Bool { book.at(AccountBook.claude, ms)?.key == other.key }
        let mineOrg = book.mineOf(AccountBook.claude)?.org
        let foreign = mineOrg == nil ? [] : history.filter { $0.org != nil && $0.org != mineOrg }
        let org = foreign.last?.org
        let readings = foreign.filter { $0.org == org }.map { WeeklySample($0.at, $0.percent) }
        resetLineValue = nil; staleLineValue = nil
        guard let last = readings.last, now.milliseconds - last.atMs <= Self.stale else {
            current = nil
            lineValue = WeeklySplit.unknown(other.name, app: "Claude 앱")
            return
        }
        let windows = WeeklyUsageMath.windows(readings, responses.values.filter { theirs($0.atMs) }, presence: allPresence.filter(theirs))
        current = windows.last
        lineValue = WeeklySplit.named(other.name, WeeklyUsageMath.line(windows[windows.count - 1], zone: zone))
    }

    private func scan(since: Date) {
        scanSucceeded = tail.scan(roots: [projects], since: since, forgetQuiet: false) { line in
            guard let found = WeeklyUsageMath.parseLogLine(line) else { return }
            responses[found.key] = found.activity
            if found.activity.tokens > 0 { latestResponseMs = max(latestResponseMs, found.activity.atMs) }
        }
    }

    // MARK: store (weekly-usage.json, v3 as on Windows)

    static func iso(_ ms: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(milliseconds: ms))
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let store, let root = ShareFiles.json(store.path) else { return }
        storedWeeks = (root["weeks"] as? [[String: Any]] ?? []).compactMap { w in
            guard let start = JSONValue.isoDate(w["start"]), let end = JSONValue.isoDate(w["end"]) else { return nil }
            return WeeklyWindow(startMs: start.milliseconds, endMs: end.milliseconds, account: AppJSON.int64(w["accountPercent"]).map { Int($0) } ?? 0,
                                thisPc: AppJSON.int64(w["thisPcPercent"]).map { Int($0) } ?? 0, tokens: AppJSON.int64(w["tokens"]) ?? 0)
        }
        for run in DriveShare.rows(root, "presence") where run.count == 2 && run[1] >= run[0] && run[1] - run[0] < 20_000 {
            for m in run[0]...run[1] { presence.insert(m * Self.minute) }
        }
        let diskSamples = DriveShare.rows(root, "apiSamples").filter { $0.count == 2 }.map { WeeklySample($0[0], Int($0[1])) }
        let combined = (diskSamples + apiSamples).enumerated()
            .sorted { ($0.element.atMs, $0.offset) < ($1.element.atMs, $1.offset) }
            .map(\.element)
        var mergedSamples: [WeeklySample] = []
        for sample in combined {
            if let last = mergedSamples.last, last.atMs == sample.atMs {
                mergedSamples[mergedSamples.count - 1] = sample
            } else {
                WeeklyUsageMath.addCompressed(&mergedSamples, sample)
            }
        }
        apiSamples = mergedSamples
        // A switch flipped before the first load wins over the stored one.
        if let enabled = root["usageApi"] as? Bool, !userSet { apiEnabledValue = enabled }
        if renewNote == nil { renewNote = root["renewNote"] as? String }
        if resetMs == 0, let stored = AppJSON.int64(root["weeklyReset"]) { resetMs = stored }
        if storedAccountKey == nil, let key = root["accountKey"] as? String, !key.isEmpty { storedAccountKey = key }
    }

    private func save(_ now: Date, force: Bool) {
        guard let store, force || (dirty && now.timeIntervalSince(saved) >= Self.saveInterval) else { return }
        var runs: [[Int64]] = []
        for minute in presence.sorted().map({ $0 / Self.minute }) {
            if let last = runs.last, last[1] + 1 == minute { runs[runs.count - 1][1] = minute } else { runs.append([minute, minute]) }
        }
        let weeks: [[String: Any]] = storedWeeks.compactMap { w in
            guard let end = w.endMs else { return nil }
            return ["start": Self.iso(w.startMs), "end": Self.iso(end), "accountPercent": w.account, "thisPcPercent": w.thisPc, "tokens": w.tokens]
        }
        let root: [String: Any] = ["version": 3, "weeks": weeks, "presence": runs, "apiSamples": apiSamples.map { [$0.atMs, Int64($0.percent)] },
                                   "usageApi": apiEnabledValue, "renewNote": renewNote ?? NSNull(), "weeklyReset": resetMs > 0 ? resetMs : NSNull(),
                                   "accountKey": storedAccountKey ?? NSNull()]
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes]),
              (try? ShareFiles.writeWhole(data, to: store)) != nil else { return }
        dirty = false
        saved = now
    }
}
