import Foundation

/// How the user sorted one device in the device manager (group.json, shared by every device): a name of their
/// choosing, left out, folded into another device (the same computer under a new ID), or whose it is (`owner` nil for
/// the folder's default owner; devices with the same owner count as one "나"). Windows DeviceEntry.
public struct DeviceEntry: Equatable, Sendable {
    public var name: String? = nil, excluded = false, mergedInto: String? = nil, owner: String? = nil
    public init(name: String? = nil, excluded: Bool = false, mergedInto: String? = nil, owner: String? = nil) {
        self.name = name; self.excluded = excluded; self.mergedInto = mergedInto; self.owner = owner
    }
}

/// One device as the device manager lists it. `owner` as shown (the default owner's name when none is set); `mine`:
/// the same owner as this device.
public struct DeviceRow: Equatable, Sendable {
    public var id: String, name: String, isThis: Bool, lastSeen: Date?, excluded: Bool, mergedInto: String?
    public var owner = "", mine = true
}

/// Another device's file read from the share: the devices of this device's owner (`person` nil) count as "나", the
/// others as their owner. `device`: one of the user's own devices by its shown name (a merged one under the one it was
/// merged into); nil for another person's, or for one merged into this device.
public struct SharedFile {
    public var json: [String: Any], person: String?, device: String?
}

/// Writing a file whole through a temporary file next to it, so a sync client never uploads half of it.
public enum ShareFiles {
    public static func writeWhole(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.path + ".tmp"
        try data.write(to: URL(fileURLWithPath: temp))
        guard rename(temp, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    static func json(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// The user's own devices share when they were using Codex or Claude through a folder Google Drive for desktop keeps in
/// sync (Windows DriveShare, same files and JSON, so the Windows PCs and this Mac read each other). Every device writes
/// only its own small files (`devices/<id>.claude.json`, `devices/<id>.codex.json`) and reads the others'; numbers only.
/// Which devices are "mine" is kept next to them in `group.json`.
/// - folder: `…/TokenOverlay/devices`; device: this computer's ID (DeviceIdentity); name: its name, for showing only.
public final class DriveShare: @unchecked Sendable {
    public static let folderName = "TokenOverlay"
    static let fresh: TimeInterval = 9 * 86400
    static let kinds = ["codex", "claude"]
    public static let defaultOwnerName = "공유 폴더 주인"

    public let folder: URL
    public let device: String
    private let ownName: String?
    /// A device seen for the first time (its shown name), for a notice on screen.
    public var deviceAdded: ((String) -> Void)?

    private let lock = NSLock()
    private var others: [String: [String]] = [:]
    private var people: [String: [String]] = [:]
    private var shownNames: [String: String] = [:]
    /// group.json's devices, keyed by the lower-cased ID (IDs compare without case, as on Windows) with the ID as written.
    private var group: [String: (id: String, entry: DeviceEntry)]?
    private var defaultOwnerValue: String?
    private var groupStamp: (Date, Int)?

    public init(folder: URL, device: String, name: String? = nil) {
        self.folder = folder; self.device = device; self.ownName = name
    }

    public var name: String { ownName ?? device }
    /// The folder holding devices/ and group.json (…/내 드라이브/TokenOverlay).
    public var baseFolder: URL { folder.deletingLastPathComponent() }
    var groupPath: URL { baseFolder.appendingPathComponent("group.json") }
    /// The synced drive root (…/내 드라이브), or the folder the user picked, is still there.
    public var available: Bool { FileManager.default.fileExists(atPath: baseFolder.deletingLastPathComponent().path) }

    static func same(_ a: String?, _ b: String?) -> Bool { a?.lowercased() == b?.lowercased() }

    // MARK: finding the folder

    /// `~/Library/CloudStorage/GoogleDrive-<account>/내 드라이브/TokenOverlay/devices` (or "My Drive"), or nil without
    /// Google Drive. Without a TokenOverlay folder of its own, one someone else shared and this account added as a
    /// shortcut: Drive keeps that under `GoogleDrive-<account>/.shortcut-targets-by-id/<id>/TokenOverlay`.
    public static func detect(cloudStorage: URL, device: String, name: String?) -> DriveShare? {
        let fm = FileManager.default
        guard let accounts = try? fm.contentsOfDirectory(atPath: cloudStorage.path) else { return nil }
        var sharedExisting: URL?
        var fallback: URL?
        for account in accounts.sorted() where account.hasPrefix("GoogleDrive-") {
            let parent = cloudStorage.appendingPathComponent(account, isDirectory: true)
            var driveRoot: URL?
            for drive in ["내 드라이브", "My Drive"] {
                let root = parent.appendingPathComponent(drive, isDirectory: true)
                guard isDirectory(root) else { continue }
                if isDirectory(root.appendingPathComponent(folderName)) {
                    return at(root, device: device, name: name)
                }
                if driveRoot == nil { driveRoot = root }
            }
            if driveRoot != nil {
                if sharedExisting == nil, let target = sharedTarget(parent) { sharedExisting = target }
                if fallback == nil { fallback = driveRoot }
            }
        }
        if let chosen = sharedExisting ?? fallback {
            return at(chosen, device: device, name: name)
        }
        return nil
    }

    static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    /// `<parent>/.shortcut-targets-by-id/<id>` holding a TokenOverlay folder, or nil.
    public static func sharedTarget(_ parent: URL) -> URL? {
        let targets = parent.appendingPathComponent(".shortcut-targets-by-id", isDirectory: true)
        guard let ids = try? FileManager.default.contentsOfDirectory(atPath: targets.path) else { return nil }
        return ids.sorted().map { targets.appendingPathComponent($0, isDirectory: true) }
            .first { isDirectory($0.appendingPathComponent(folderName)) }
    }

    /// The share inside a folder the user picked (or the Drive root): `<folder>/TokenOverlay/devices`. Picking the
    /// TokenOverlay folder itself means the same.
    public static func at(_ root: URL, device: String, name: String?) -> DriveShare {
        DriveShare(folder: pickedRoot(root).appendingPathComponent(folderName, isDirectory: true).appendingPathComponent("devices", isDirectory: true),
                   device: device, name: name)
    }

    public static func pickedRoot(_ picked: URL) -> URL {
        let trimmed = picked.standardizedFileURL
        let fm = FileManager.default
        if trimmed.lastPathComponent.lowercased() == folderName.lowercased(),
           isDirectory(trimmed.appendingPathComponent("devices")) || fm.fileExists(atPath: trimmed.appendingPathComponent("group.json").path) {
            return trimmed.deletingLastPathComponent()
        }
        return picked
    }

    // MARK: status

    /// "연결됨 · 내 기기 2대 (DESKTOP-1, 노트북)", from the files read last time; merged devices count once.
    public var status: String {
        lock.withLock {
            let group = loadGroup()
            var seen: [String] = []
            for id in others.values.joined() where !isExcluded(group, id) {
                let root = rootOf(group, id)
                if Self.same(root, device) || seen.contains(where: { Self.same($0, root) }) { continue }
                seen.append(root)
            }
            let names = seen.map { shown(group, $0) }.sorted()
            let me = shown(group, rootOf(group, device))
            var personNames: [String] = []
            for id in people.values.joined() {
                let person = personName(group, id)
                if !personNames.contains(where: { Self.same($0, person) }) { personNames.append(person) }
            }
            personNames.sort()
            return (names.isEmpty ? "연결됨 · 이 기기만 (\(me)) · 다른 기기에도 설치하면 합쳐짐"
                    : "연결됨 · 내 기기 \(names.count + 1)대 (\(([me] + names).joined(separator: ", ")))")
                + (personNames.isEmpty ? "" : " · 다른 사람 \(personNames.joined(separator: ", "))")
        }
    }

    /// The name devices without an owner of their own go by on someone else's screen; nil until it is given.
    public var defaultOwner: String? { lock.withLock { _ = loadGroup(); return defaultOwnerValue } }

    /// The weekly line's two names: this device, and the other device read last time ("내 다른 기기" for two or more).
    public func splitNames() -> WeeklySplit.Names {
        lock.withLock {
            let group = loadGroup()
            let me = rootOf(group, device)
            var rest: [String] = []
            for id in others.values.joined() where !isExcluded(group, id) {
                let root = rootOf(group, id)
                if Self.same(root, me) || rest.contains(where: { Self.same($0, root) }) { continue }
                rest.append(root)
            }
            return WeeklySplit.Names(shown(group, me), rest.count == 1 ? shown(group, rest[0]) : "내 다른 기기")
        }
    }

    // MARK: files

    func hasOwnFile(_ kind: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(device).\(kind).json").path)
    }

    /// `kind`: "codex" or "claude". Written whole through a temporary file. Returns false when it could not be written.
    @discardableResult
    public func write(_ kind: String, _ payload: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes]) else { return false }
        return (try? ShareFiles.writeWhole(data, to: folder.appendingPathComponent("\(device).\(kind).json"))) != nil
    }

    /// The user's other devices' files of this kind; other people's are left out.
    public func readOthers(_ kind: String, now: Date) -> [[String: Any]] {
        readShared(kind, now: now).filter { $0.person == nil }.map(\.json)
    }

    private func files(_ kind: String) -> [(id: String, path: String)] {
        let suffix = ".\(kind).json"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.sorted().filter { $0.hasSuffix(suffix) && $0.count > suffix.count }
            .map { (String($0.dropLast(suffix.count)), folder.appendingPathComponent($0).path) }
    }

    /// The other devices' files of this kind written in the last nine days, minus the ones left out, each with its
    /// owner when that is someone else. A device seen for the first time joins the group (default owner) and is announced.
    public func readShared(_ kind: String, now: Date) -> [SharedFile] {
        var result: [SharedFile] = []
        var added: [String] = []
        lock.withLock {
            var ids: [String] = [], persons: [String] = []
            defer { others[kind] = ids; people[kind] = persons }
            guard Self.isDirectory(folder) else { return }
            var group = loadGroup()
            var changed = addIfNew(&group, device)
            for (id, path) in files(kind) where !Self.same(id, device) {
                guard let written = ShareFiles.modified(path), now.timeIntervalSince(written) <= Self.fresh,
                      let json = ShareFiles.json(path) else { continue }
                shownNames[id.lowercased()] = Self.payloadName(json) ?? id
                if addIfNew(&group, id) { changed = true; added.append(shown(group, id)) }
                if isExcluded(group, id) { continue }
                if isMine(group, id) {
                    let root = rootOf(group, id)
                    result.append(SharedFile(json: json, person: nil, device: Self.same(root, device) ? nil : shown(group, root)))
                    ids.append(id)
                } else {
                    result.append(SharedFile(json: json, person: personName(group, id), device: nil))
                    persons.append(id)
                }
            }
            if changed { saveGroup(group) }
        }
        for shown in added { deviceAdded?(shown) }
        return result
    }

    /// Every device that ever wrote here, this one first, then the last seen first, with how the user sorted it.
    public func listDevices() -> [DeviceRow] {
        lock.withLock {
            let group = loadGroup()
            var seen: [String: (id: String, at: Date)] = [:]
            for kind in Self.kinds {
                for (id, path) in files(kind) {
                    guard let at = ShareFiles.modified(path) else { continue }
                    if let known = seen[id.lowercased()], known.at >= at { continue }
                    seen[id.lowercased()] = (id, at)
                    if shownNames[id.lowercased()] == nil { shownNames[id.lowercased()] = ShareFiles.json(path).flatMap(Self.payloadName) ?? id }
                }
            }
            var all: [String] = []
            for id in seen.values.map(\.id).sorted() + group.values.map(\.id).sorted() + [device]
                where !all.contains(where: { Self.same($0, id) }) { all.append(id) }
            let rows = all.map { id in
                DeviceRow(id: id, name: shown(group, id), isThis: Self.same(id, device), lastSeen: seen[id.lowercased()]?.at,
                          excluded: isExcluded(group, id), mergedInto: group[id.lowercased()]?.entry.mergedInto,
                          owner: personName(group, id), mine: isMine(group, id))
            }
            return rows.enumerated().sorted { a, b in
                if a.element.isThis != b.element.isThis { return a.element.isThis }
                let x = a.element.lastSeen ?? .distantPast, y = b.element.lastSeen ?? .distantPast
                return x != y ? x > y : a.offset < b.offset
            }.map(\.element)
        }
    }

    // MARK: sorting devices

    public func rename(_ id: String, _ shown: String?) {
        change(id) { $0.name = (shown?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// Whose device it is; empty (or the default owner's own name) puts it back with the default owner.
    public func setOwner(_ id: String, _ owner: String?) {
        var shown = Self.shownName(owner)
        lock.withLock {
            _ = loadGroup()
            if let name = shown, Self.same(name, defaultOwnerValue) { shown = nil }
        }
        change(id) { $0.owner = shown }
    }

    public func setDefaultOwner(_ owner: String?) {
        lock.withLock {
            let group = loadGroup()
            defaultOwnerValue = Self.shownName(owner)
            saveGroup(group)
        }
    }

    public func setExcluded(_ id: String, _ excluded: Bool) {
        if Self.same(id, device) { return }
        change(id) { $0.excluded = excluded }
    }

    /// The same computer under two IDs: the older one is shown and counted as the newer one.
    public func merge(_ from: String, into: String) {
        if Self.same(from, into) { return }
        lock.withLock {
            var group = loadGroup()
            let target = rootOf(group, into)
            if Self.same(from, target) { return }
            let fromKey = from.lowercased()
            let targetKey = target.lowercased()
            // Collect every device that reaches `from` (directly or via multiple hops) before mutating,
            // so Dictionary iteration order never breaks multi-hop detection, while guarding against cycles.
            var toCompress: [String] = []
            for (key, value) in group where key != fromKey && key != targetKey {
                guard let first = value.entry.mergedInto, !first.isEmpty else { continue }
                var current = first
                var visited: Set<String> = [key]
                while !current.isEmpty {
                    let curKey = current.lowercased()
                    if curKey == fromKey {
                        toCompress.append(key)
                        break
                    }
                    if !visited.insert(curKey).inserted { break }
                    guard let next = group[curKey]?.entry.mergedInto else { break }
                    current = next
                }
            }
            for key in toCompress {
                group[key]?.entry.mergedInto = target
            }
            var entry = group[fromKey] ?? (from, DeviceEntry())
            entry.entry.mergedInto = target
            group[fromKey] = entry
            _ = addIfNew(&group, target)
            saveGroup(group)
        }
    }

    public func unmerge(_ id: String) { change(id) { $0.mergedInto = nil } }

    /// Takes a device off the list and removes its files here; if it is still running it simply comes back.
    public func remove(_ id: String) {
        // group.json is written by every device: an ID that is not a plain file name never reaches the delete.
        if Self.same(id, device) || !Self.isPlainId(id) { return }
        lock.withLock {
            for kind in Self.kinds { try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id).\(kind).json")) }
            var group = loadGroup()
            group[id.lowercased()] = nil
            for (key, value) in group where Self.same(value.entry.mergedInto, id) { group[key]!.entry.mergedInto = nil }
            shownNames[id.lowercased()] = nil
            saveGroup(group)
        }
    }

    private func change(_ id: String, _ edit: (inout DeviceEntry) -> Void) {
        lock.withLock {
            var group = loadGroup()
            var entry = group[id.lowercased()] ?? (id, DeviceEntry())
            edit(&entry.entry)
            group[id.lowercased()] = entry
            saveGroup(group)
        }
    }

    private func addIfNew(_ group: inout [String: (id: String, entry: DeviceEntry)], _ id: String) -> Bool {
        guard group[id.lowercased()] == nil else { return false }
        group[id.lowercased()] = (id, DeviceEntry())
        return true
    }

    // Callers hold the lock.
    private func shown(_ group: [String: (id: String, entry: DeviceEntry)], _ id: String) -> String {
        Self.shownName(group[id.lowercased()]?.entry.name) ?? (Self.same(id, device) ? name : shownNames[id.lowercased()] ?? id)
    }

    private func rootOf(_ group: [String: (id: String, entry: DeviceEntry)], _ id: String) -> String {
        var current = id
        var visited: Set<String> = [current.lowercased()]
        while let next = group[current.lowercased()]?.entry.mergedInto, !next.isEmpty {
            let nextKey = next.lowercased()
            if !visited.insert(nextKey).inserted { break }
            current = group[nextKey]?.id ?? next
        }
        return current
    }

    private func isExcluded(_ group: [String: (id: String, entry: DeviceEntry)], _ id: String) -> Bool {
        group[id.lowercased()]?.entry.excluded == true || group[rootOf(group, id).lowercased()]?.entry.excluded == true
    }

    /// A merged device goes with the owner of the one it was merged into.
    private func ownerOf(_ group: [String: (id: String, entry: DeviceEntry)], _ id: String) -> String? {
        Self.shownName(group[rootOf(group, id).lowercased()]?.entry.owner)
    }

    private func isMine(_ group: [String: (id: String, entry: DeviceEntry)], _ id: String) -> Bool {
        Self.same(ownerOf(group, id), ownerOf(group, device))
    }

    private func personName(_ group: [String: (id: String, entry: DeviceEntry)], _ id: String) -> String {
        ownerOf(group, id) ?? defaultOwnerValue ?? Self.defaultOwnerName
    }

    public static func isPlainId(_ id: String) -> Bool {
        guard !id.isEmpty, id != ".", id != ".." else { return false }
        // Windows' invalid file name characters, so an ID is safe on every device that reads group.json.
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        return id.unicodeScalars.allSatisfy { !invalid.contains($0) }
    }

    /// Another device's own name for itself, as shown in menus and notices: one line, at most 40 characters.
    static func payloadName(_ json: [String: Any]) -> String? { shownName(json["name"] as? String) }

    public static func shownName(_ name: String?) -> String? {
        let text = String((name ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
            .trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return nil }
        return text.count <= 40 ? text : String(text.prefix(39)) + "…"
    }

    // MARK: group.json

    /// group.json, read again only when another device changed it. Callers hold the lock.
    private func loadGroup() -> [String: (id: String, entry: DeviceEntry)] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: groupPath.path)
        let stamp = attributes.map { (($0[.modificationDate] as? Date) ?? .distantPast, ($0[.size] as? NSNumber)?.intValue ?? 0) }
        if let group, stamp?.0 == groupStamp?.0, stamp?.1 == groupStamp?.1 { return group }
        var loaded: [String: (id: String, entry: DeviceEntry)] = [:]
        var owner: String?
        if stamp != nil {
            guard let root = ShareFiles.json(groupPath.path) else { return group ?? [:] }
            for (id, value) in root["devices"] as? [String: Any] ?? [:] {
                let entry = value as? [String: Any] ?? [:]
                loaded[id.lowercased()] = (id, DeviceEntry(name: entry["name"] as? String, excluded: entry["excluded"] as? Bool ?? false,
                                                           mergedInto: entry["mergedInto"] as? String, owner: entry["owner"] as? String))
            }
            owner = root["defaultOwner"] as? String
        }
        group = loaded
        defaultOwnerValue = Self.shownName(owner)
        groupStamp = stamp
        return loaded
    }

    /// Indented camelCase like Windows' System.Text.Json (every field written, null included), so every device round-trips it.
    private func saveGroup(_ group: [String: (id: String, entry: DeviceEntry)]) {
        func value(_ text: String?) -> Any { text ?? NSNull() }
        var devices: [String: Any] = [:]
        for (_, item) in group {
            devices[item.id] = ["name": value(item.entry.name), "excluded": item.entry.excluded,
                                "mergedInto": value(item.entry.mergedInto), "owner": value(item.entry.owner)]
        }
        let root: [String: Any] = ["version": 1, "devices": devices, "defaultOwner": value(defaultOwnerValue)]
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              (try? ShareFiles.writeWhole(data, to: groupPath)) != nil else { return }
        self.group = group
        let attributes = try? FileManager.default.attributesOfItem(atPath: groupPath.path)
        groupStamp = attributes.map { (($0[.modificationDate] as? Date) ?? .distantPast, ($0[.size] as? NSNumber)?.intValue ?? 0) }
    }

    // MARK: reading rows

    /// `[[a, b, c], …]` under the given property → rows of whole numbers; anything else is skipped.
    public static func rows(_ json: [String: Any], _ property: String) -> [[Int64]] {
        guard let rows = json[property] as? [Any] else { return [] }
        return rows.compactMap { row in (row as? [Any]).map { $0.compactMap(AppJSON.int64) } }
    }

    /// Which device a shared file came from, for bug reports: its name, else its ID.
    public static func label(_ json: [String: Any]) -> String {
        for key in ["name", "device"] { if let text = json[key] as? String, !text.isEmpty { return text } }
        return "?"
    }

    /// The device manager's "마지막으로 보임": "방금", "5분 전", "3시간 전", "2일 전" (DeviceManagerForm.Ago).
    public static func ago(_ span: TimeInterval) -> String {
        span < 120 ? "방금" : span < 3600 ? "\(Int(span / 60))분 전" : span < 86400 ? "\(Int(span / 3600))시간 전" : "\(Int(span / 86400))일 전"
    }

    /// Unix ms → local "MM-dd HH:mm" for bug reports; 0 → "-".
    public static func when(_ ms: Int64) -> String {
        guard ms > 0 else { return "-" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: Date(milliseconds: ms))
    }
}

/// Keeps the share connected on its own: while Google Drive is missing it is looked for again once a minute; switched
/// off, nothing is written or read. A folder picked in the device manager replaces the Google Drive root
/// (Windows DriveShareLink).
public final class DriveShareLink: @unchecked Sendable {
    static let retry: TimeInterval = 60
    private let lock = NSLock()
    private let detect: () -> DriveShare?
    private let device: String, deviceName: String?
    private var current: DriveShare?
    private var next: TimeInterval?
    private var enabledValue: Bool
    private var override: String?
    /// Passed on to every share it connects (a new device seen there).
    public var deviceAdded: ((String) -> Void)?

    public init(detect: @escaping () -> DriveShare?, enabled: Bool, folderOverride: String? = nil, device: String = "", name: String? = nil) {
        self.detect = detect; self.enabledValue = enabled; self.device = device; self.deviceName = name
        self.override = folderOverride.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    }

    public var enabled: Bool {
        get { lock.withLock { enabledValue } }
        set { lock.withLock { enabledValue = newValue; next = nil } }
    }

    /// Nil: the Google Drive root found on its own.
    public var folderOverride: String? {
        get { lock.withLock { override } }
        set { lock.withLock { override = newValue.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }; current = nil; next = nil } }
    }

    public func share() -> DriveShare? {
        lock.withLock {
            guard enabledValue else { return nil }
            let now = ProcessInfo.processInfo.systemUptime
            if let share = current, !share.available { current = nil; next = nil }
            if current == nil && (next.map { now >= $0 } ?? true) {
                if let chosen = override {
                    current = DriveShare.isDirectory(URL(fileURLWithPath: chosen)) ? DriveShare.at(URL(fileURLWithPath: chosen), device: device, name: deviceName) : nil
                } else {
                    current = detect()
                }
                current?.deviceAdded = deviceAdded
                next = now + Self.retry
            }
            return current
        }
    }

    public var status: String {
        let (enabled, share, override) = lock.withLock { (enabledValue, current, self.override) }
        if !enabled { return "꺼짐 · 이 PC 사용만 '나'로 셈" }
        if let share { return share.status }
        return override == nil ? "구글 드라이브 찾는 중… (데스크톱 앱이 켜지면 자동 연결)" : "지정한 공유 폴더를 찾는 중…"
    }
}
