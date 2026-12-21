import Foundation

/// One reading of the account's Codex weekly percent: when, the percent, and when that week ends.
/// `local`: logged with a request from one of the user's devices (so that device was busy right then); false for a
/// reading asked from Codex in between. `person`: 0 for the user's own devices, 1, 2, … for other people (or, in the
/// second time line, the user's other devices each on their own). `weight`: what the logged request spent, priced like
/// the API (CodexWeeklyMath.weight); NaN when not known (a device on a version that does not share it).
public struct CodexWeeklySample: Equatable, Sendable {
    public var atMs: Int64, percent: Int, resetMs: Int64, local: Bool, person: Int, weight: Double
    public init(_ atMs: Int64, _ percent: Int, _ resetMs: Int64, local: Bool = true, person: Int = 0, weight: Double = 0) {
        self.atMs = atMs; self.percent = percent; self.resetMs = resetMs; self.local = local; self.person = person; self.weight = weight
    }
    public static func == (a: Self, b: Self) -> Bool {
        a.atMs == b.atMs && a.percent == b.percent && a.resetMs == b.resetMs && a.local == b.local && a.person == b.person
            && (a.weight == b.weight || (a.weight.isNaN && b.weight.isNaN))
    }
}

/// The running Codex week: its start, end, the account's percent and the part credited to this Mac (with the user's
/// other devices sharing). `thisPcOnly`, `people`, `devices` as in WeeklyWindow.
public struct CodexWeek: Equatable, Sendable {
    public var startMs: Int64, resetMs: Int64, account: Int, thisPc: Int
    public var thisPcOnly: Int? = nil, people: [Int]? = nil, devices: [WeeklySplit.Part]? = nil
}

/// How much of the account's Codex weekly percent was spent from this Mac (Windows CodexWeeklyMath). Codex logs the
/// percent with every request; a rise between two readings close together (≤ 15 min) goes to whoever made a request in
/// that stretch, a rise across a quiet stretch to "다른 곳".
public enum CodexWeeklyMath {
    public static let quietMs: Int64 = 15 * 60 * 1000
    public static let lagMs: Int64 = 2 * 60 * 1000
    static let weekMs: Int64 = 7 * 24 * 60 * 60 * 1000
    /// The same reset is reported a second apart now and then; a real new week moves it by hours or days.
    static let sameResetMs: Int64 = 60 * 60 * 1000
    static let dropReset = 5

    /// The running week from readings oldest first; nil without a reading for a week still running.
    /// - people: how many other people the samples name (person 1 … people).
    /// - devices: how many of those, the last ones, are the user's own other devices: a rise while several of the
    ///   user's sides were busy is split by what each spent (user 2026-12-02 "토큰 비율로"), evenly when one's spend is
    ///   not known.
    public static func week(_ samples: [CodexWeeklySample], now: Date, people: Int = 0, devices: Int = 0) -> CodexWeek? {
        guard let lastSample = samples.last else { return nil }
        let reset = lastSample.resetMs
        guard reset > now.milliseconds else { return nil }
        var first = samples.count - 1
        while first > 0 && abs(samples[first - 1].resetMs - reset) < sameResetMs { first -= 1 }
        let logged = (0...people).map { person in samples.filter { $0.local && $0.person == person } }
        let requests = logged.map { $0.map(\.atMs) }
        // The requests of a person logged in the stretch before a reading (a rise may show up a little after).
        func within(_ person: Int, _ from: Int64, _ to: Int64) -> Range<Int> {
            let list = requests[person]
            var low = 0, high = list.count
            let bound = from - lagMs + 1
            while low < high { let mid = (low + high) / 2; if list[mid] < bound { low = mid + 1 } else { high = mid } }
            var end = low
            while end < list.count && list[end] <= to { end += 1 }
            return low..<end
        }
        func own(_ person: Int) -> Bool { person == 0 || person > people - devices }
        func shares(_ i: Int) -> [Double]? {
            if samples[i].atMs - samples[i - 1].atMs > quietMs { return nil }
            let busy = (0...people).filter { !within($0, samples[i - 1].atMs, samples[i].atMs).isEmpty }
            guard !busy.isEmpty else { return nil }
            var shares = [Double](repeating: 0, count: people + 1)
            let mine = busy.filter(own)
            if mine.isEmpty {
                for person in busy { shares[person] = 1 / Double(busy.count) }
                return shares
            }
            let spent = mine.map { person in logged[person][within(person, samples[i - 1].atMs, samples[i].atMs)].reduce(0.0) { $0 + $1.weight } }
            let total = spent.reduce(0, +)
            for (k, person) in mine.enumerated() {
                shares[person] = total.isNaN || total <= 0 ? 1 / Double(mine.count) : spent[k] / total
            }
            return shares
        }
        var credit = [Double](repeating: 0, count: people + 1)
        func give(_ amount: Double, _ i: Int) {
            guard amount > 0, let shares = shares(i) else { return }
            for person in 0...people { credit[person] += amount * shares[person] }
        }
        // What the week's first reading already shows: this Mac's only when it was busy right before it.
        if first > 0 { give(Double(samples[first].percent), first) }
        var highest = samples[first].percent
        var start = reset - weekMs
        var i = first + 1
        while i < samples.count {
            defer { i += 1 }
            if samples[i].percent <= highest - dropReset {
                // A low reading the next one takes back is a stale value, not a reset (2026-12-02: the laptop's 50%
                // after 56%); a drop on the last reading waits for the next.
                if i + 1 >= samples.count || samples[i + 1].percent > highest - dropReset { continue }
                start = samples[i].atMs
                highest = samples[i].percent
                credit = [Double](repeating: 0, count: people + 1)
                give(Double(samples[i].percent), i)
                continue
            }
            let rise = samples[i].percent - highest
            if rise <= 0 { continue }
            give(Double(rise), i)
            highest = samples[i].percent
        }
        return CodexWeek(startMs: start, resetMs: reset, account: highest, thisPc: min(WeeklyUsageMath.round(credit[0]), highest),
                         people: people == 0 ? nil : credit[1...].map(WeeklyUsageMath.round))
    }

    public static func line(_ week: CodexWeek, names: WeeklySplit.Names? = nil, people: [String]? = nil, zone: TimeZone = .current) -> String {
        "이번주 \(WeeklySplit.since(Date(milliseconds: week.startMs), zone: zone))~ · "
            + WeeklySplit.text(account: week.account, mine: week.thisPc, thisPcOnly: week.thisPcOnly, names: names,
                               people: WeeklyUsageMath.parts(people, week.people), devices: week.devices?.map { (name: $0.name, percent: $0.percent) })
    }

    /// A token_count line → its Codex weekly reading, or nil; other limits (per model, premium) are left out.
    public static func parseLine(_ line: String) -> CodexWeeklySample? {
        guard let root = JSONValue.object(line), let payload = root["payload"] as? [String: Any],
              let limits = payload["rate_limits"] as? [String: Any], limits["limit_id"] as? String == "codex",
              let at = JSONValue.isoDate(root["timestamp"]) else { return nil }
        for name in ["primary", "secondary"] {
            guard let window = limits[name] as? [String: Any], AppJSON.int64(window["window_minutes"]) == 7 * 24 * 60,
                  let used = JSONValue.double(window["used_percent"]), let resets = AppJSON.int64(window["resets_at"]) else { continue }
            return CodexWeeklySample(at.milliseconds, WeeklyUsageMath.round(used), resets * 1000, weight: weight(payload["info"]))
        }
        return nil
    }

    /// A request's spend from token_count's info.last_token_usage, priced like the API: cached input a tenth of the
    /// rest, output eight times. Only a ratio between the user's devices. 0 without usage.
    public static func weight(_ info: Any?) -> Double {
        guard let info = info as? [String: Any], let last = info["last_token_usage"] as? [String: Any] else { return 0 }
        func n(_ name: String) -> Int64 { max(0, AppJSON.int64(last[name]) ?? 0) }
        let cached = min(n("cached_input_tokens"), n("input_tokens"))
        return Double(n("input_tokens") - cached) + Double(cached) / 10 + 8 * Double(n("output_tokens"))
    }
}
