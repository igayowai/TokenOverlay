import Darwin

/// Lightweight Darwin memory-pressure helpers for trimming reclaimable libmalloc magazines
/// after heavy startup or periodic directory/log scans.
public enum AppMemory {
    /// Advises libmalloc to release unused/empty magazines across all zones back to the OS.
    public static func releaseUnusedMalloc() {
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}
