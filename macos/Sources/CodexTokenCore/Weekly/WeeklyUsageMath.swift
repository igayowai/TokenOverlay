import Foundation

/// One reading of the account's weekly percent (Claude app's record, the usage API, or another device): when, and the
/// percent of the plan used (whole account). Windows WeeklySample.
public struct WeeklySample: Equatable, Sendable {
    public var atMs: Int64, percent: Int
    public init(_ atMs: Int64, _ percent: Int) { self.atMs = atMs; self.percent = percent }
}

/// One model response logged on this Mac: when, its tokens (input incl. cache + output, like the capsule), and its
/// weight (input 1, cache write 1.25, cache read 0.1, output 5) for splitting a rise between devices busy at once.
public struct WeeklyActivity: Equatable, Sendable {
    public var atMs: Int64, tokens: Int64, weight: Double
    public init(_ atMs: Int64, _ tokens: Int64, weight: Double = 0) { self.atMs = atMs; self.tokens = tokens; self.weight = weight }
}

/// One stretch between two weekly resets; `endMs` nil for the running one. `thisPc`: this Mac with the user's other
/// devices sharing through Google Drive; `thisPcOnly`: set when other devices share, this Mac alone. `people`: other
/// people's parts in the order given. `devices`: the user's other devices with their parts (WeeklySplit.deviceParts).
public struct WeeklyWindow: Equatable, Sendable {
    public var startMs: Int64, endMs: Int64?, account: Int, thisPc: Int, tokens: Int64
    public var thisPcOnly: Int? = nil, people: [Int]? = nil, devices: [WeeklySplit.Part]? = nil
    public init(startMs: Int64, endMs: Int64?, account: Int, thisPc: Int, tokens: Int64, thisPcOnly: Int? = nil,
                people: [Int]? = nil, devices: [WeeklySplit.Part]? = nil) {
        self.startMs = startMs; self.endMs = endMs; self.account = account; self.thisPc = thisPc; self.tokens = tokens
        self.thisPcOnly = thisPcOnly; self.people = people; self.devices = devices
    }
}

/// Someone else on the account (or one of the user's devices as a side of its own): the moments they were busy and
/// their weighted use ([ms, weight]).
public struct WeeklyParty: Sendable {
    public var seen: [Int64], weights: [(atMs: Int64, weight: Double)]
    public init(seen: [Int64], weights: [(atMs: Int64, weight: Double)]) { self.seen = seen; self.weights = weights }
}

/// What the usage API (or the Mac's own reader feeding it) said: the weekly percent, a status, whether to back off, the
/// reset time and Codex's reset credits. Windows UsageApiResult.
public struct UsageApiResult: Equatable, Sendable {
    public var weeklyPercent: Int?, status: String, retryLater: Bool, resetMs: Int64?, resetCredits: Int?
    public init(_ weeklyPercent: Int?, _ status: String, retryLater: Bool = false, resetMs: Int64? = nil, resetCredits: Int? = nil) {
        self.weeklyPercent = weeklyPercent; self.status = status; self.retryLater = retryLater
        self.resetMs = resetMs; self.resetCredits = resetCredits
    }
}

extension WeeklySplit {
    /// The user's other devices with their whole-percent parts of what is not this Mac's alone (mine - own): the ones
    /// busy this week or with a part, by their unrounded credit, the rounding evened out on the biggest so the parts add
    /// up. Nil when there are more than `mostDevices` to name (Windows WeeklySplit.DeviceParts).
    public static func deviceParts(mine: Int, own: Int, devices: [(name: String, credit: Double, busy: Bool)]) -> [Part]? {
        let rest = max(0, mine - min(own, mine))
        var parts = devices.map { (name: $0.name, percent: max(0, Int($0.credit.rounded(.toNearestOrEven))), busy: $0.busy) }
        while !parts.isEmpty {
            let sum = parts.reduce(0) { $0 + $1.percent }
            if sum == rest { break }
            // The biggest, a busy one before an idle one on a tie, the first of equals (a stable sort's first).
            var biggest = 0
            for i in parts.indices.dropFirst() where parts[i].percent > parts[biggest].percent
                || (parts[i].percent == parts[biggest].percent && parts[i].busy && !parts[biggest].busy) { biggest = i }
            parts[biggest].percent += rest > sum ? 1 : -1
        }
        let shown = parts.filter { $0.busy || $0.percent > 0 }.map { Part($0.name, $0.percent) }
        return shown.count > mostDevices ? nil : shown
    }
}

/// How much of the account's weekly percent was spent from this Mac (Windows WeeklyUsageMath). The percent is
/// account-wide and weighted by model, so every rise between two readings is credited to the sides busy in that
/// stretch (a logged Code response or the Claude window in front for this Mac; the share's minutes for the user's other
/// devices and for other people), and left to "다른 곳" when nobody was.
public enum WeeklyUsageMath {
    /// The percent trails real use a little: a rise may show up shortly after the last response.
    public static let lagMs: Int64 = 2 * 60 * 1000

    /// Index of the first entry later than `at` in a sorted list.
    static func after(_ list: [Int64], _ at: Int64) -> Int {
        var low = 0, high = list.count
        while low < high {
            let mid = (low + high) / 2
            if list[mid] <= at { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// One side's busy moments and weighted use.
    struct Side {
        let seen: [Int64], times: [Int64], sums: [Double]
        init(seen: [Int64], weights: [(atMs: Int64, weight: Double)]) {
            self.seen = seen.sorted()
            let sorted = weights.filter { $0.weight > 0 }.enumerated().sorted { ($0.element.atMs, $0.offset) < ($1.element.atMs, $1.offset) }.map(\.element)
            times = sorted.map(\.atMs)
            var sums = [0.0]
            for w in sorted { sums.append(sums.last! + w.weight) }
            self.sums = sums
        }
        func active(_ from: Int64, _ to: Int64) -> Bool { after(seen, to) > after(seen, from - lagMs) }
        func weight(_ from: Int64, _ to: Int64) -> Double { sums[after(times, to)] - sums[after(times, from - lagMs)] }
    }

    /// How a rise is shared among the sides busy in the stretch: by weight when every busy one has weighted use, else
    /// all to this Mac's side (0) when that was busy, else evenly. Nil when nobody was busy.
    static func shares(_ sides: [Side], _ from: Int64, _ to: Int64) -> [Double]? {
        let active = sides.indices.filter { sides[$0].active(from, to) }
        guard !active.isEmpty else { return nil }
        var shares = [Double](repeating: 0, count: sides.count)
        let weights = active.map { sides[$0].weight(from, to) }
        if weights.allSatisfy({ $0 > 0 }) {
            let total = weights.reduce(0, +)
            for (i, k) in active.enumerated() { shares[k] = weights[i] / total }
        } else if active[0] == 0 {
            shares[0] = 1
        } else {
            for k in active { shares[k] = 1 / Double(active.count) }
        }
        return shares
    }

    static func round(_ value: Double) -> Int { Int(value.rounded(.toNearestOrEven)) }

    /// Oldest first; the last one is the running week. A falling percent is a reset.
    /// - presence: moments the Claude window was in front on this Mac.
    /// - others: the user's other devices' weighted use ([ms, weight]); a rise both were busy for is shared by weight.
    /// - people: other people's sides; each window's `people` has their parts in the same order.
    /// - ownWeights: weighted use from the user's other devices belonging to side 0 ("me") when sharing with `people`.
    public static func windows(_ samples: [WeeklySample], _ activity: [WeeklyActivity], presence: [Int64] = [],
                               others: [(atMs: Int64, weight: Double)]? = nil, people: [WeeklyParty]? = nil,
                               ownWeights: [(atMs: Int64, weight: Double)] = []) -> [WeeklyWindow] {
        guard !samples.isEmpty else { return [] }
        let sorted = activity.filter { $0.tokens > 0 }.enumerated().sorted { ($0.element.atMs, $0.offset) < ($1.element.atMs, $1.offset) }.map(\.element)
        let times = sorted.map(\.atMs)
        var sums: [Int64] = [0]
        for a in sorted { sums.append(sums.last! + a.tokens) }
        func tokens(_ from: Int64, _ to: Int64?) -> Int64 { sums[to.map { after(times, $0) } ?? sorted.count] - sums[after(times, from)] }
        var sides = [Side(seen: times + presence, weights: sorted.map { (atMs: $0.atMs, weight: $0.weight) } + ownWeights)]
        if let others {
            let weighted = others.filter { $0.weight > 0 }
            sides.append(Side(seen: weighted.map(\.atMs), weights: weighted))
        }
        let firstPerson = sides.count
        for person in people ?? [] { sides.append(Side(seen: person.seen, weights: person.weights)) }
        var credit = [Double](repeating: 0, count: sides.count)
        let hasPeople = !(people ?? []).isEmpty
        func splitParts(total: Int) -> (thisPc: Int, people: [Int]?) {
            var raw = [credit[0]]
            if hasPeople { raw.append(contentsOf: credit[firstPerson...]) }
            var rounded = raw.map(round)
            var excess = rounded.reduce(0, +) - max(0, total)
            while excess > 0 {
                var pick: Int?
                var pickResidual = Double.infinity
                for i in rounded.indices where rounded[i] > 0 {
                    // Smallest residual (raw - rounded) = most rounded up (smallest fractional part among rounded-up entries).
                    // Break ties by larger rounded share, then later index.
                    let residual = raw[i] - Double(rounded[i])
                    if let best = pick {
                        let diff = residual - pickResidual
                        if diff < -1e-12 || (abs(diff) <= 1e-12 && (rounded[i] > rounded[best] || (rounded[i] == rounded[best] && i > best))) {
                            pick = i
                            pickResidual = residual
                        }
                    } else {
                        pick = i
                        pickResidual = residual
                    }
                }
                guard let chosen = pick else { break }
                rounded[chosen] -= 1
                excess -= 1
            }
            return (rounded[0], hasPeople ? Array(rounded.dropFirst()) : nil)
        }
        func give(_ amount: Double, _ from: Int64, _ to: Int64) {
            guard amount > 0, let shares = shares(sides, from, to) else { return }
            for k in sides.indices { credit[k] += amount * shares[k] }
        }
        var result: [WeeklyWindow] = []
        // The first reading's percent was spent before the record began: nobody can tell where.
        var start = samples[0].atMs
        for i in 1..<max(1, samples.count) {
            let before = samples[i - 1], now = samples[i]
            if now.percent < before.percent {
                let parts = splitParts(total: before.percent)
                result.append(WeeklyWindow(startMs: start, endMs: now.atMs, account: before.percent, thisPc: parts.thisPc,
                                           tokens: tokens(start, now.atMs), people: parts.people))
                start = now.atMs
                credit = [Double](repeating: 0, count: sides.count)
                // Whatever the new week already shows was spent between the reset and this reading.
                give(Double(now.percent), before.atMs, now.atMs)
            } else {
                give(Double(now.percent - before.percent), before.atMs, now.atMs)
            }
        }
        let lastParts = splitParts(total: samples.last!.percent)
        result.append(WeeklyWindow(startMs: start, endMs: nil, account: samples.last!.percent, thisPc: lastParts.thisPc,
                                   tokens: tokens(start, nil), people: lastParts.people))
        return result
    }

    /// The app's 15-minute record and the one-minute readings as one time line; a small dip (≤ 2 points within 10
    /// minutes) is rounding noise between the sources, not a reset.
    public static func merge(_ first: [WeeklySample], _ second: [WeeklySample]) -> [WeeklySample] {
        let all = (first + second).enumerated().sorted { ($0.element.atMs, $0.offset) < ($1.element.atMs, $1.offset) }.map(\.element)
        var merged: [WeeklySample] = []
        for sample in all {
            if let last = merged.last {
                if sample.atMs == last.atMs { continue }
                if sample.percent > 0 && sample.percent < last.percent && last.percent - sample.percent <= 2 && sample.atMs - last.atMs < 10 * 60_000 { continue }
            }
            merged.append(sample)
        }
        return merged
    }

    /// Keeps the first and the last reading of every unchanged run: all that attribution needs.
    public static func addCompressed(_ list: inout [WeeklySample], _ sample: WeeklySample) {
        if list.count >= 2 && list[list.count - 1].percent == sample.percent && list[list.count - 2].percent == sample.percent {
            list[list.count - 1] = sample
        } else {
            list.append(sample)
        }
    }

    /// Names with their parts, for the line; none without both.
    public static func parts(_ names: [String]?, _ parts: [Int]?) -> [(name: String, percent: Int)]? {
        guard let names, let parts else { return nil }
        return zip(names, parts).map { (name: $0, percent: $1) }
    }

    /// "이번주 9(금)~ · 나 5% · 다른 곳 3% · 계정 8%", or with the share "PC 1% · LAPTOP 6% · @친구1 2% · …".
    public static func line(_ week: WeeklyWindow, names: WeeklySplit.Names? = nil, people: [String]? = nil, zone: TimeZone = .current) -> String {
        "이번주 \(WeeklySplit.since(Date(milliseconds: week.startMs), zone: zone))~ · "
            + WeeklySplit.text(account: week.account, mine: week.thisPc, thisPcOnly: week.thisPcOnly, names: names,
                               people: parts(people, week.people), devices: week.devices?.map { (name: $0.name, percent: $0.percent) })
    }

    /// Under the user's week while Claude Code is signed in to another account (AccountBook.codeOther).
    public static func codeOtherLine(_ name: String) -> String { "Claude Code 로그인: \(WeeklySplit.lineName(name)) · \(WeeklySplit.loginAction)" }

    /// {"samples":[{"t":ms,"org":"…","u":{"sd":weekly %}}]} → the latest organization's weekly readings.
    public static func parseHistory(_ json: String) -> [WeeklySample] {
        let list = parseHistoryByOrg(json)
        guard let last = list.last else { return [] }
        return list.filter { $0.org == last.org }.map { WeeklySample($0.at, $0.percent) }
    }

    /// Every reading with the derived key of the organization it was read for (AccountBook.key), oldest first.
    public static func parseHistoryByOrg(_ json: String) -> [(at: Int64, org: String?, percent: Int)] {
        guard let root = JSONValue.object(json), let samples = root["samples"] as? [Any] else { return [] }
        var list: [(at: Int64, org: String?, percent: Int)] = []
        for case let sample as [String: Any] in samples {
            guard let at = AppJSON.int64(sample["t"]), let u = sample["u"] as? [String: Any], let sd = JSONValue.double(u["sd"]) else { continue }
            let org = (sample["org"] as? String).flatMap { $0.isEmpty ? nil : AccountBook.key($0) }
            list.append((at, org, round(sd)))
        }
        return list.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }

    /// One session-log line → the response it records, or nil. Key `message.id|requestId`: one response is logged once
    /// per content block.
    public static func parseLogLine(_ line: String) -> (key: String, activity: WeeklyActivity)? {
        guard let root = JSONValue.object(line), root["type"] as? String == "assistant",
              let message = root["message"] as? [String: Any], let id = message["id"] as? String,
              let usage = message["usage"] as? [String: Any], let at = JSONValue.isoDate(root["timestamp"]) else { return nil }
        func n(_ key: String) -> Int64 { AppJSON.int64(usage[key]) ?? 0 }
        let tokens = n("input_tokens") + n("cache_creation_input_tokens") + n("cache_read_input_tokens") + n("output_tokens")
        let weight = Double(n("input_tokens")) + 1.25 * Double(n("cache_creation_input_tokens"))
            + 0.1 * Double(n("cache_read_input_tokens")) + 5 * Double(n("output_tokens"))
        return (id + "|" + (root["requestId"] as? String ?? ""), WeeklyActivity(at.milliseconds, tokens, weight: weight))
    }
}

extension Date {
    /// Unix milliseconds, rounded down like DateTimeOffset.ToUnixTimeMilliseconds.
    public var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded(.down)) }
    public init(milliseconds: Int64) { self.init(timeIntervalSince1970: Double(milliseconds) / 1000) }
}
