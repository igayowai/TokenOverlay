import Foundation
import Darwin
import IOKit

// The meters' readings (Windows CpuUsage.cs, GpuSensor.cs; docs/port-spec/ui.md §4.1, §4.2): the whole Mac's processor
// use, memory in use and the graphics processor's use. Read without permissions, about once a second, while the
// meters are on (menu "CPU·램·GPU 표시", off by default).

/// A meter's fill (0 to 1) as the whole percent the bar shows (TokenStripForm.CpuPercent).
public enum MeterFormat {
    public static func percent(_ fill: Double?) -> Int? {
        guard let fill, fill.isFinite else { return nil }
        // .NET Math.Round rounds half to even.
        return Int((min(max(fill, 0), 1) * 100).rounded(.toNearestOrEven))
    }
}

/// Processor use from the kernel's running tick totals (Windows' GetSystemTimes fallback; the Mac has no "% Processor
/// Utility" counter): `1 − idle/total` between two readings.
public final class CpuLoad {
    private static let host = mach_host_self()
    private var last: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?

    public init() {}

    /// The share in use since the previous call (0 to 1); nil on the first call or when the kernel gives no reading.
    public func sample() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(Self.host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return nil }
        let now = (user: info.cpu_ticks.0, system: info.cpu_ticks.1, idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
        defer { last = now }
        guard let before = last else { return nil }
        // The counters are 32-bit and wrap (about every 50 days on ten cores): differences wrap with them.
        let idle = Int64(now.idle &- before.idle)
        let total = Int64(now.user &- before.user) + Int64(now.system &- before.system) + idle + Int64(now.nice &- before.nice)
        return Self.between((0, 0), (idle, total))
    }

    /// CpuUsage.Between: the share busy between two (idle, total) readings; nil when no time passed.
    public static func between(_ before: (idle: Int64, total: Int64), _ after: (idle: Int64, total: Int64)) -> Double? {
        let total = after.total - before.total
        guard total > 0 else { return nil }
        return min(max(1 - Double(after.idle - before.idle) / Double(total), 0), 1)
    }
}

/// Memory in use, total less what is available (Windows: `1 − AvailPhys/TotalPhys`). On a Mac "available" is what
/// Activity Monitor does not count as "Memory Used": used = app memory (internal − purgeable) + wired + compressed.
public enum MemoryUse {
    public static func fraction(internalPages: UInt64, purgeable: UInt64, wired: UInt64, compressed: UInt64, pageSize: UInt64,
                                total: UInt64) -> Double? {
        guard total > 0 else { return nil }
        let pages = Double(internalPages) - Double(purgeable) + Double(wired) + Double(compressed)
        return min(max(pages * Double(pageSize) / Double(total), 0), 1)
    }

    /// Now, from `host_statistics64(HOST_VM_INFO64)` and the physical memory size.
    public static func read() -> Double? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return nil }
        return fraction(internalPages: UInt64(info.internal_page_count), purgeable: UInt64(info.purgeable_count),
                        wired: UInt64(info.wire_count), compressed: UInt64(info.compressor_page_count),
                        pageSize: UInt64(vm_kernel_page_size), total: ProcessInfo.processInfo.physicalMemory)
    }
}

/// The third meter. Windows reads an NVIDIA card's fan speed (fill) and temperature (foot) through NVML; a Mac has
/// neither, so the bar is the graphics processor's use (IORegistry, no root) and the foot its whole percent. `temp`
/// stays for a temperature source (none is readable without private interfaces; PORT-PLAN: GPU use, else left out).
public struct GpuReading: Equatable, Sendable {
    public var use: Int?
    public var temp: Int?

    public init(use: Int?, temp: Int? = nil) { self.use = use; self.temp = temp }

    public var fill: Double? { use.map { Double(min(max($0, 0), 100)) / 100 } }

    /// The bar's foot: a temperature as `63°` when known, else the use's whole percent, else `—`.
    public static func label(_ gpu: GpuReading?) -> String {
        if let t = gpu?.temp { return "\(t)°" }
        if let use = gpu?.use { return "\(min(max(use, 0), 100))" }
        return "—"
    }
}

/// The graphics processor's use: `IOAccelerator` → `PerformanceStatistics` → `Device Utilization %` (Activity
/// Monitor's GPU history reads the same). The busiest accelerator when there are several.
public enum GpuUse {
    public static func parse(_ statistics: [String: Any]) -> Int? {
        for key in ["Device Utilization %", "GPU Activity(%)"] {
            if let n = statistics[key] as? NSNumber { return min(max(n.intValue, 0), 100) }
        }
        return nil
    }

    public static func read() -> GpuReading? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Int?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let value = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any], let use = parse(value) else { continue }
            best = max(best ?? 0, use)
        }
        return best.map { GpuReading(use: $0) }
    }
}

/// Hardware spec captions shown under the three meter bars (CPU model, RAM capacity, GPU).
public enum MeterHardware {
    public static func cpuShortName(_ brand: String?) -> String? {
        guard let brand else { return nil }
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))
        var cleaned = brand.trimmingCharacters(in: trimSet)
        guard !cleaned.isEmpty else { return nil }

        // Strip trademark/registered symbols and trailing frequency (`@ 3.40GHz`).
        cleaned = replacing(cleaned, pattern: #"(?i)\((?:R|TM)\)|[®™]"#, with: "")
        cleaned = replacing(cleaned, pattern: #"\s*@.*$"#, with: "")
        // Strip generic processor/core-count noise.
        cleaned = replacing(cleaned, pattern: #"(?i)\b\d+-Core\b|\bCPU\b|\bProcessor\b"#, with: "")
        cleaned = collapseSpaces(cleaned)
        guard !cleaned.isEmpty else { return nil }

        // Apple Silicon: "Apple M4 Pro" -> "M4 Pro", "Apple M6" -> "M6".
        if cleaned.lowercased().hasPrefix("apple ") {
            let stripped = String(cleaned.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            return stripped.isEmpty ? nil : stripped
        }

        // Intel Core Ultra: "Intel Core Ultra 9 285K" -> "Ultra 9".
        if let ultra = firstMatch(cleaned, pattern: #"(?i)\bCore\s+(Ultra\s+\d+)\b"#) {
            return collapseSpaces(ultra)
        }

        // Intel Core i-series: "Intel Core i7-13700K" -> "i7-13700K".
        if let coreI = firstMatch(cleaned, pattern: #"(?i)\bCore\s+(i[3579]-[A-Za-z0-9]+)\b"#) {
            return coreI
        }

        // AMD Ryzen: "AMD Ryzen 9 9950X" -> "9950X", "AMD Ryzen 7 PRO 7840U" -> "7840U",
        // "AMD Ryzen AI 9 HX 370" -> "HX 370", "AMD Ryzen AI 9 HX PRO 375" -> "HX 375".
        if let ryzenAI = firstRyzenAI(cleaned) {
            return ryzenAI
        }
        if let ryzen = firstMatch(cleaned, pattern: #"(?i)\bRyzen\s+(?:(?:PRO\s+)?[3579](?:\s+PRO)?|Threadripper(?:\s+PRO)?)\s+([A-Za-z0-9]*\d[A-Za-z0-9]*)\b"#) {
            return ryzen
        }

        return cleaned
    }

    public static func ramCapacityLabel(_ bytes: UInt64) -> String? {
        guard bytes > 0 else { return nil }
        let gb = Int((Double(bytes) / 1_073_741_824).rounded())
        guard gb > 0 else { return nil }
        if gb >= 1024 && gb % 1024 == 0 { return "\(gb / 1024)TB" }
        return "\(gb)GB"
    }

    public static func readCpuBrand() -> String? {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix(size).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public static let labels: [String] = [
        cpuShortName(readCpuBrand()) ?? "CPU",
        ramCapacityLabel(ProcessInfo.processInfo.physicalMemory) ?? "RAM",
        "GPU",
    ]

    private static func replacing(_ s: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return s }
        let range = NSRange(s.startIndex..., in: s)
        return regex.stringByReplacingMatches(in: s, range: range, withTemplate: template)
    }

    private static func firstMatch(_ s: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: s) else { return nil }
        return String(s[range])
    }

    private static func firstRyzenAI(_ s: String) -> String? {
        let pattern = #"(?i)\bRyzen\s+AI\s+(?:(?:Max\+?\s+)?(?:PRO\s+)?(?:[3579]\s+)?(?:PRO\s+)?)(?:(HX)\s+)?(?:PRO\s+)?([A-Za-z0-9]*\d[A-Za-z0-9]*)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              match.numberOfRanges > 2,
              let modelRange = Range(match.range(at: 2), in: s) else { return nil }
        let model = String(s[modelRange])
        if let hxRange = Range(match.range(at: 1), in: s) {
            return "\(s[hxRange]) \(model)"
        }
        return model
    }

    private static func collapseSpaces(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// The meters' readings and the CPU lines, as last read (TokenStripForm.SetMeters / SetTopLines).
public struct MeterState: Equatable, Sendable {
    public var cpu: Double?
    public var ram: Double?
    public var gpu: GpuReading?
    /// `nil` = measuring before first reading; `[]` = measured with 0 processes > 3%.
    public var rows: [CpuTop.TopRow]?
    public var captions: [String]

    public init(cpu: Double? = nil, ram: Double? = nil, gpu: GpuReading? = nil,
                rows: [CpuTop.TopRow]? = nil, captions: [String] = MeterHardware.labels) {
        self.cpu = cpu
        self.ram = ram
        self.gpu = gpu
        self.rows = rows
        self.captions = captions
    }

    public var visibleTopRowCount: Int {
        guard let rows else { return 1 }
        return min(rows.count, CpuTop.rowCount)
    }

    /// True when two meter states render identically in the capsule (comparing rounded whole percents, GPU label,
    /// top rows, and bar captions).
    public func visuallyEqual(to other: MeterState) -> Bool {
        MeterFormat.percent(cpu) == MeterFormat.percent(other.cpu)
            && MeterFormat.percent(ram) == MeterFormat.percent(other.ram)
            && MeterFormat.percent(gpu?.fill) == MeterFormat.percent(other.gpu?.fill)
            && GpuReading.label(gpu) == GpuReading.label(other.gpu)
            && rows == other.rows
            && captions == other.captions
    }
}
