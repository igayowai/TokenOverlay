import CryptoKit
import Foundation
import SystemConfiguration
import IOKit

/// The overlay's own folders (Windows OverlayFolders): settings and caches in Application Support, the daily logs where
/// macOS keeps logs. Nothing here lives inside the app bundle, so replacing the app keeps them.
public enum OverlayFolders {
    /// ~/Library/Application Support/TokenOverlay (Windows %APPDATA%\TokenOverlay).
    public static var dataFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("TokenOverlay", isDirectory: true)
    }

    /// ~/Library/Application Support/TokenOverlay/settings.json
    public static var settingsFile: URL { dataFolder.appendingPathComponent("settings.json") }

    /// Written once the first start's setup ran (Windows `first-run-done`).
    public static var firstRunMarker: URL { dataFolder.appendingPathComponent("first-run-done") }

    /// ~/Library/Logs/TokenOverlay (Windows %APPDATA%\TokenOverlay\logs).
    public static var logsFolder: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        return library.appendingPathComponent("Logs/TokenOverlay", isDirectory: true)
    }

    /// The user's Desktop, where the bug-report zip goes (as on Windows).
    public static var desktop: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
    }
}

/// Who this computer is, without any account (Windows DeviceIdentity): `pc-` + 8 hex of SHA-256 over the machine's
/// hardware UUID (IOPlatformUUID on a Mac, MachineGuid on Windows), so the original cannot be read back. The `pc-`
/// prefix is kept for the drive share, which both systems read. Without a UUID a random id is kept in the data folder.
public enum DeviceIdentity {
    public static let id: String = make(folder: OverlayFolders.dataFolder)

    /// This Mac's ID; `dataFolder` holds `device-id.txt` for the random fallback.
    public static func id(dataFolder: URL) -> String { make(folder: dataFolder) }

    /// The name the drive share shows: "Mac-mini" (the Bonjour name without .local), else the computer's name.
    public static func name() -> String {
        if let local = SCDynamicStoreCopyLocalHostName(nil) as String?, !local.isEmpty { return local }
        return Host.current().localizedName ?? "Mac"
    }

    public static func fromMachineGuid(_ guid: String) -> String {
        let text = "TokenOverlay|" + guid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hex = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return "pc-" + hex.prefix(8)
    }

    static func make(folder: URL) -> String {
        if let uuid = platformUUID(), !uuid.isEmpty { return fromMachineGuid(uuid) }
        let path = folder.appendingPathComponent("device-id.txt")
        if let stored = try? String(contentsOf: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           stored.count > 3, stored.hasPrefix("pc-") { return stored }
        let made = "pc-" + (0..<4).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(made.utf8).write(to: path, options: .atomic)
            return made
        } catch { return "pc-unknown" }
    }

    static func platformUUID() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }
}
