import Darwin
import Foundation

public struct ProcessSample: Sendable, Codable, Equatable {
    public let pid: Int32
    public let name: String
    /// CPU usage where 100% = one fully busy core (Activity Monitor style);
    /// can exceed 100% for multi-threaded processes.
    public let cpuPercent: Double
    /// Physical memory footprint (`ri_phys_footprint`): private + compressed +
    /// IOKit mappings, the figure Activity Monitor and `top` show as memory.
    /// (Name kept for API compatibility; it is not RSS.)
    public let residentBytes: UInt64
    /// Executable path when readable via libproc (used to attribute engine VMs).
    public let executablePath: String?
    /// Per-process disk throughput (bytes/sec) from `ri_diskio_bytesread` /
    /// `ri_diskio_byteswritten` deltas between samples.
    public let diskReadBytesPerSecond: Double
    public let diskWriteBytesPerSecond: Double

    public init(
        pid: Int32,
        name: String,
        cpuPercent: Double,
        residentBytes: UInt64,
        executablePath: String? = nil,
        diskReadBytesPerSecond: Double = 0,
        diskWriteBytesPerSecond: Double = 0
    ) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.residentBytes = residentBytes
        self.executablePath = executablePath
        self.diskReadBytesPerSecond = diskReadBytesPerSecond
        self.diskWriteBytesPerSecond = diskWriteBytesPerSecond
    }
}

/// Samples per-process CPU time and resident memory via libproc.
/// CPU percent is derived from deltas of cumulative CPU time between samples.
public final class ProcessSampler {
    private struct Previous {
        let cpuTimeNs: UInt64
        let startAbstime: UInt64
        let name: String
        let executablePath: String?
        let diskReadBytes: UInt64
        let diskWriteBytes: UInt64
    }

    private var previous: [Int32: Previous] = [:]
    private var previousTimestampNs: UInt64 = 0
    private var pidBuffer: [pid_t] = []

    public init() {}

    /// Captures the baseline so the next `sample(nowNs:)` returns real deltas.
    /// Call once at engine startup.
    public func prime(nowNs: UInt64 = MonotonicClock.nowNs()) {
        _ = sample(nowNs: nowNs)
    }

    /// Returns samples for every readable process. The first call (and any call
    /// with non-positive elapsed time) returns an empty list.
    public func sample(nowNs: UInt64 = MonotonicClock.nowNs()) -> [ProcessSample] {
        let pids = listPIDs()
        let elapsedNs = previousTimestampNs > 0 && nowNs > previousTimestampNs ? nowNs - previousTimestampNs : 0

        var results: [ProcessSample] = []
        results.reserveCapacity(pids.count)
        var next: [Int32: Previous] = [:]
        next.reserveCapacity(pids.count)

        for pid in pids {
            guard let usage = Self.rusage(for: pid) else { continue }
            // On Apple Silicon these counters are in mach absolute time units
            // (24 MHz on M-series), so convert to nanoseconds via timebase.
            let rawCPUTime = usage.ri_user_time &+ usage.ri_system_time
            let cpuTimeNs = MonotonicClock.absoluteTicksToNanoseconds(rawCPUTime)
            let start = usage.ri_proc_start_abstime
            // Physical footprint, not RSS: RSS under-reports memory-mapped
            // guests like Docker's VM (2.3 GB RSS vs 8.4 GB footprint).
            let resident = usage.ri_phys_footprint

            let name: String
            let executablePath: String?
            let diskRead = usage.ri_diskio_bytesread
            let diskWrite = usage.ri_diskio_byteswritten
            var cpuPercent = 0.0
            var readRate = 0.0
            var writeRate = 0.0
            if let old = previous[pid], old.startAbstime == start {
                name = old.name
                executablePath = old.executablePath
                if elapsedNs > 0 {
                    let seconds = Double(elapsedNs) / 1_000_000_000.0
                    if cpuTimeNs >= old.cpuTimeNs {
                        cpuPercent = Double(cpuTimeNs - old.cpuTimeNs) / Double(elapsedNs) * 100.0
                    }
                    if diskRead >= old.diskReadBytes {
                        readRate = Double(diskRead - old.diskReadBytes) / seconds
                    }
                    if diskWrite >= old.diskWriteBytes {
                        writeRate = Double(diskWrite - old.diskWriteBytes) / seconds
                    }
                }
            } else {
                name = Self.processName(pid: pid) ?? "pid \(pid)"
                executablePath = Self.executablePath(pid: pid)
            }

            next[pid] = Previous(
                cpuTimeNs: cpuTimeNs,
                startAbstime: start,
                name: name,
                executablePath: executablePath,
                diskReadBytes: diskRead,
                diskWriteBytes: diskWrite
            )
            if elapsedNs > 0 {
                results.append(
                    ProcessSample(
                        pid: pid,
                        name: name,
                        cpuPercent: max(cpuPercent, 0),
                        residentBytes: resident,
                        executablePath: executablePath,
                        diskReadBytesPerSecond: max(readRate, 0),
                        diskWriteBytesPerSecond: max(writeRate, 0)
                    )
                )
            }
        }

        previous = next
        previousTimestampNs = nowNs
        return results
    }

    private func listPIDs() -> [pid_t] {
        let estimate = Int(proc_listallpids(nil, 0))
        guard estimate > 0 else { return [] }
        let capacity = estimate + 64
        if pidBuffer.count < capacity {
            pidBuffer = [pid_t](repeating: 0, count: capacity)
        }
        let count = pidBuffer.withUnsafeMutableBufferPointer { buffer -> Int32 in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<pid_t>.stride))
        }
        guard count > 0 else { return [] }
        return Array(pidBuffer.prefix(Int(count))).filter { $0 > 0 }
    }

    private static func processName(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func rusage(for pid: Int32) -> rusage_info_v2? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { reboundPointer in
                proc_pid_rusage(pid, RUSAGE_INFO_V2, reboundPointer)
            }
        }
        return result == 0 ? info : nil
    }
}

public enum MonotonicClock {
    public static func nowNs() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Converts mach absolute time units to nanoseconds using the host timebase.
    /// `proc_pid_rusage` CPU counters are reported in absolute-time units on
    /// Apple Silicon (24 MHz), not nanoseconds.
    public static func absoluteTicksToNanoseconds(_ ticks: UInt64) -> UInt64 {
        let info = timebase
        guard info.denom != 0 else { return ticks }
        if info.numer == info.denom { return ticks }
        return UInt64((Double(ticks) * Double(info.numer) / Double(info.denom)).rounded())
    }
}

/// Tracks this process's own CPU and resident memory so the app can display
/// (and hold itself to) the < 0.5% CPU / < 60 MB budget.
public final class SelfUsageTracker {
    private var lastCPUTimeNs: UInt64?
    private var lastWallNs: UInt64

    public init() {
        lastWallNs = MonotonicClock.nowNs()
        lastCPUTimeNs = Self.processCPUTimeNs()
    }

    public func sample() -> SelfUsage {
        let wallNow = MonotonicClock.nowNs()
        let cpuNow = Self.processCPUTimeNs()
        var cpuPercent = 0.0
        if let lastCPUTimeNs, let cpuNow, wallNow > lastWallNs, cpuNow >= lastCPUTimeNs {
            cpuPercent = Double(cpuNow - lastCPUTimeNs) / Double(wallNow - lastWallNs) * 100.0
        }
        if let cpuNow { lastCPUTimeNs = cpuNow }
        lastWallNs = wallNow

        var footprintBytes: UInt64 = 0
        var info = rusage_info_v2()
        let pid = getpid()
        let result = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { reboundPointer in
                proc_pid_rusage(pid, RUSAGE_INFO_V2, reboundPointer)
            }
        }
        if result == 0 {
            // Physical footprint excludes clean shared framework pages that RSS
            // counts, and matches what Activity Monitor calls "Memory".
            footprintBytes = info.ri_phys_footprint
        }
        return SelfUsage(cpuPercent: cpuPercent, footprintBytes: footprintBytes)
    }

    private static func processCPUTimeNs() -> UInt64? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let user = UInt64(usage.ru_utime.tv_sec) * 1_000_000_000 &+ UInt64(usage.ru_utime.tv_usec) * 1_000
        let system = UInt64(usage.ru_stime.tv_sec) * 1_000_000_000 &+ UInt64(usage.ru_stime.tv_usec) * 1_000
        return user &+ system
    }
}
