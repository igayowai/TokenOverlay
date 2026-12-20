// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace TokenOverlay;

// The meters' readings: the whole PC's processor use and memory in use (the third bar, the graphics card, is GpuSensor). Processor use is read once
// a second the way Task Manager reads it ("% Processor Utility", which counts
// clock boost and can pass 100, shown capped at 100). Where that counter is missing, Windows' running totals of idle,
// kernel and user time stand in ("% Processor Time"; kernel time includes idle time).
internal sealed class CpuUsage : IDisposable
{
    private const uint PdhFmtDouble = 0x00000200;

    [StructLayout(LayoutKind.Explicit)]
    private struct PdhValue
    {
        [FieldOffset(0)] public uint Status;
        [FieldOffset(8)] public double Double;
    }

    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    private static extern uint PdhOpenQuery(string? source, IntPtr user, out IntPtr query);
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    private static extern uint PdhAddEnglishCounter(IntPtr query, string path, IntPtr user, out IntPtr counter);
    [DllImport("pdh.dll")]
    private static extern uint PdhCollectQueryData(IntPtr query);
    [DllImport("pdh.dll")]
    private static extern uint PdhGetFormattedCounterValue(IntPtr counter, uint format, IntPtr type, out PdhValue value);
    [DllImport("pdh.dll")]
    private static extern uint PdhCloseQuery(IntPtr query);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

    private IntPtr _query;
    private IntPtr _counter;
    private bool _pdhTried;
    private int _opening;
    private bool _disposed;
    private (long Idle, long Total)? _last;

    // The share in use since the previous call (0 to 1); null until the counter is open, on the first reading, or when
    // Windows gives no reading.
    public double? Sample()
    {
        if (!Volatile.Read(ref _pdhTried))
        {
            // Opening the counter takes 0.5–0.9 s here, longer right after Windows starts. It is opened on a worker:
            // done inside the first Tick it held back the first poll, so the first numbers waited for it (2026-11-21).
            if (Interlocked.Exchange(ref _opening, 1) == 0) Task.Run(OpenCounter);
            return null;
        }
        if (_query != IntPtr.Zero)
        {
            // The first collection only sets the starting point.
            if (PdhCollectQueryData(_query) == 0 && PdhGetFormattedCounterValue(_counter, PdhFmtDouble, IntPtr.Zero, out var value) == 0
                && value.Status is 0 or 1) return Math.Clamp(value.Double / 100, 0, 1);
            return null;
        }
        if (!GetSystemTimes(out var idle, out var kernel, out var user)) return null;
        var now = (idle, kernel + user);
        var last = _last;
        _last = now;
        return last is { } before ? Between(before, now) : null;
    }

    private void OpenCounter()
    {
        var query = IntPtr.Zero;
        var counter = IntPtr.Zero;
        try
        {
            if (PdhOpenQuery(null, IntPtr.Zero, out query) == 0
                && PdhAddEnglishCounter(query, @"\Processor Information(_Total)\% Processor Utility", IntPtr.Zero, out counter) != 0)
            {
                PdhCloseQuery(query);
                query = IntPtr.Zero;
            }
            // The first collection only sets the starting point; taken here, the next Sample already has a reading.
            if (query != IntPtr.Zero) PdhCollectQueryData(query);
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { query = IntPtr.Zero; }
        lock (this)
        {
            if (_disposed) { if (query != IntPtr.Zero) PdhCloseQuery(query); return; }
            _counter = counter;
            _query = query;
            Volatile.Write(ref _pdhTried, true);
        }
    }

    internal static double? Between((long Idle, long Total) before, (long Idle, long Total) after)
    {
        var total = after.Total - before.Total;
        if (total <= 0) return null;
        return Math.Clamp(1 - (double)(after.Idle - before.Idle) / total, 0, 1);
    }

    public void Dispose()
    {
        lock (this)
        {
            _disposed = true;
            if (_query != IntPtr.Zero) PdhCloseQuery(_query);
            _query = IntPtr.Zero;
        }
    }

    // Memory in use, as Task Manager counts it: physical memory less what is available (0 to 1).
    [StructLayout(LayoutKind.Sequential)]
    private struct MemoryStatus
    {
        public uint Length, Load;
        public ulong TotalPhys, AvailPhys, TotalPageFile, AvailPageFile, TotalVirtual, AvailVirtual, AvailExtendedVirtual;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GlobalMemoryStatusEx(ref MemoryStatus status);

    public static double? Memory()
    {
        var status = new MemoryStatus { Length = (uint)Marshal.SizeOf<MemoryStatus>() };
        if (!GlobalMemoryStatusEx(ref status) || status.TotalPhys == 0) return null;
        return Math.Clamp(1 - (double)status.AvailPhys / status.TotalPhys, 0, 1);
    }

    internal static ulong TotalPhysicalMemory()
    {
        var status = new MemoryStatus { Length = (uint)Marshal.SizeOf<MemoryStatus>() };
        return GlobalMemoryStatusEx(ref status) ? status.TotalPhys : 0;
    }
}

// Hardware spec captions shown under the three meter bars (CPU model, RAM capacity, GPU).
internal static class MeterHardware
{
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetPhysicallyInstalledSystemMemory(out ulong totalMemoryInKilobytes);

    private static readonly Lazy<string[]> _labels = new(() =>
    [
        CpuShortName(ReadCpuBrand()) ?? "CPU",
        RamCapacityLabel(ReadTotalMemoryBytes()) ?? "RAM",
        "GPU"
    ]);

    internal static string[] Labels => _labels.Value;

    internal static string? CpuShortName(string? brand)
    {
        if (brand is null) return null;
        var cleaned = TrimBrand(brand);
        if (cleaned.Length == 0) return null;

        // Strip trademark/registered symbols and trailing frequency (`@ 3.40GHz`).
        cleaned = Regex.Replace(cleaned, @"(?i)\((?:R|TM)\)|[®™]", "");
        cleaned = Regex.Replace(cleaned, @"\s*@.*$", "");
        // Strip generic processor/core-count noise.
        cleaned = Regex.Replace(cleaned, @"(?i)\b\d+-Core\b|\bCPU\b|\bProcessor\b", "");
        cleaned = CollapseSpaces(cleaned);
        if (cleaned.Length == 0) return null;

        // Apple Silicon: "Apple M4 Pro" -> "M4 Pro", "Apple M6" -> "M6".
        if (cleaned.StartsWith("Apple ", StringComparison.OrdinalIgnoreCase))
        {
            var stripped = cleaned[6..].Trim();
            return stripped.Length == 0 ? null : stripped;
        }

        // Intel Core Ultra: "Intel Core Ultra 9 285K" -> "Ultra 9".
        if (FirstMatch(cleaned, @"(?i)\bCore\s+(Ultra\s+\d+)\b") is { } ultra)
            return CollapseSpaces(ultra);

        // Intel Core i-series: "Intel Core i7-13700K" -> "i7-13700K".
        if (FirstMatch(cleaned, @"(?i)\bCore\s+(i[3579]-[A-Za-z0-9]+)\b") is { } coreI)
            return coreI;

        // AMD Ryzen: "AMD Ryzen 9 9950X" -> "9950X", "AMD Ryzen 7 PRO 7840U" -> "7840U",
        // "AMD Ryzen AI 9 HX 370" -> "HX 370", "AMD Ryzen AI 9 HX PRO 375" -> "HX 375".
        if (FirstRyzenAi(cleaned) is { } ryzenAi)
            return ryzenAi;
        if (FirstMatch(cleaned, @"(?i)\bRyzen\s+(?:(?:PRO\s+)?[3579](?:\s+PRO)?|Threadripper(?:\s+PRO)?)\s+([A-Za-z0-9]*\d[A-Za-z0-9]*)\b") is { } ryzen)
            return ryzen;

        return cleaned;
    }

    internal static string? RamCapacityLabel(ulong bytes)
    {
        if (bytes == 0) return null;
        var gb = (long)Math.Round(bytes / 1_073_741_824.0, MidpointRounding.AwayFromZero);
        if (gb <= 0) return null;
        return gb >= 1024 && gb % 1024 == 0 ? $"{gb / 1024}TB" : $"{gb}GB";
    }

    internal static string? ReadCpuBrand()
    {
        try
        {
            var raw = Registry.GetValue(@"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\CentralProcessor\0", "ProcessorNameString", null) as string;
            if (raw is null) return null;
            var trimmed = TrimBrand(raw);
            return trimmed.Length == 0 ? null : trimmed;
        }
        catch
        {
            return null;
        }
    }

    internal static ulong ReadTotalMemoryBytes()
    {
        try
        {
            if (GetPhysicallyInstalledSystemMemory(out var kb) && kb > 0 && kb <= ulong.MaxValue / 1024)
                return kb * 1024UL;
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { }
        return CpuUsage.TotalPhysicalMemory();
    }

    private static string TrimBrand(string text)
    {
        var start = 0;
        var end = text.Length - 1;
        while (start <= end && (char.IsWhiteSpace(text[start]) || text[start] == '\0')) start++;
        while (end >= start && (char.IsWhiteSpace(text[end]) || text[end] == '\0')) end--;
        return start > end ? "" : text[start..(end + 1)];
    }

    private static string? FirstMatch(string input, string pattern)
    {
        var match = Regex.Match(input, pattern);
        return match.Success && match.Groups.Count > 1 && match.Groups[1].Success ? match.Groups[1].Value : null;
    }

    private static string? FirstRyzenAi(string input)
    {
        var match = Regex.Match(input, @"(?i)\bRyzen\s+AI\s+(?:(?:Max\+?\s+)?(?:PRO\s+)?(?:[3579]\s+)?(?:PRO\s+)?)(?:(HX)\s+)?(?:PRO\s+)?([A-Za-z0-9]*\d[A-Za-z0-9]*)\b");
        if (!match.Success || match.Groups.Count <= 2 || !match.Groups[2].Success) return null;
        var model = match.Groups[2].Value;
        return match.Groups[1].Success ? $"{match.Groups[1].Value} {model}" : model;
    }

    private static string CollapseSpaces(string text) => Regex.Replace(text.Trim(), @"\s+", " ");
}
