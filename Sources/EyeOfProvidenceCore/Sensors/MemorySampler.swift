import Darwin
import Foundation

public enum MemoryPressureLevel: String, Sendable, Codable, Equatable {
    case normal
    case warning
    case critical

    public var displayName: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }
}

/// One memory reading. `usedBytes` follows Activity Monitor's "Memory Used"
/// shape: app memory (internal minus purgeable) + wired + compressed.
public struct MemorySample: Sendable, Codable, Equatable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedBytes: UInt64
    public let freeBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressure: MemoryPressureLevel
    public let pressureRawValue: Int?

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        appBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        cachedBytes: UInt64,
        freeBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        pressure: MemoryPressureLevel,
        pressureRawValue: Int?
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.freeBytes = freeBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure
        self.pressureRawValue = pressureRawValue
    }
}

/// Pure helpers for memory math, shared with tests.
public enum MemoryMath {
    /// Activity Monitor-like used memory: (internal − purgeable) + wired + compressor.
    public static func usedBytes(appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64) -> UInt64 {
        appBytes &+ wiredBytes &+ compressedBytes
    }

    /// XNU `kern.memorystatus_vm_pressure_level` values:
    /// 1 = normal, 2 = warning, 4 = critical. Unknown values fall back to normal.
    public static func pressureLevel(raw: Int?) -> MemoryPressureLevel {
        guard let raw else { return .normal }
        if raw >= 4 { return .critical }
        if raw >= 2 { return .warning }
        return .normal
    }
}

/// Swift mirror of XNU's `struct xsw_usage` returned by `vm.swapusage`.
private struct SwapUsage {
    var total: UInt64 = 0
    var available: UInt64 = 0
    var used: UInt64 = 0
    var pageSize: UInt32 = 0
    var encrypted: Int32 = 0
}

public final class MemorySampler {
    private let totalBytes: UInt64

    public init(totalBytes: UInt64? = nil) {
        self.totalBytes = totalBytes ?? Sysctl.uint64("hw.memsize") ?? 0
    }

    public func sample() -> MemorySample {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize == 0 ? 16384 : pageSize)

        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integerPointer in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, integerPointer, &count)
            }
        }

        var appBytes: UInt64 = 0
        var wiredBytes: UInt64 = 0
        var compressedBytes: UInt64 = 0
        var cachedBytes: UInt64 = 0
        var freeBytes: UInt64 = 0

        if result == KERN_SUCCESS {
            let internalPages = UInt64(stats.internal_page_count)
            let purgeablePages = UInt64(stats.purgeable_count)
            let appPages = internalPages > purgeablePages ? internalPages - purgeablePages : 0
            appBytes = appPages * page
            wiredBytes = UInt64(stats.wire_count) * page
            compressedBytes = UInt64(stats.compressor_page_count) * page
            cachedBytes = (UInt64(stats.external_page_count) + purgeablePages) * page
            freeBytes = (UInt64(stats.free_count) + UInt64(stats.speculative_count)) * page
        }

        let usedBytes = MemoryMath.usedBytes(
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes
        )

        let swap = Self.readSwap()
        let pressureRaw = Sysctl.int("kern.memorystatus_vm_pressure_level")
        let pressure = MemoryMath.pressureLevel(raw: pressureRaw)

        return MemorySample(
            totalBytes: totalBytes,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cachedBytes,
            freeBytes: freeBytes,
            swapUsedBytes: swap?.used ?? 0,
            swapTotalBytes: swap?.total ?? 0,
            pressure: pressure,
            pressureRawValue: pressureRaw
        )
    }

    private static func readSwap() -> (total: UInt64, used: UInt64, available: UInt64)? {
        var usage = SwapUsage()
        var size = MemoryLayout<SwapUsage>.size
        let result = sysctlbyname("vm.swapusage", &usage, &size, nil, 0)
        guard result == 0 else { return nil }
        return (usage.total, usage.used, usage.available)
    }
}
