import Foundation
import IOKit

public struct GPUSample: Sendable, Codable, Equatable {
    /// "Device Utilization %" from the GPU accelerator's performance statistics.
    public let utilizationPercent: Double?
    public let inUseMemoryBytes: UInt64?
    public let allocatedMemoryBytes: UInt64?

    public init(utilizationPercent: Double?, inUseMemoryBytes: UInt64?, allocatedMemoryBytes: UInt64?) {
        self.utilizationPercent = utilizationPercent
        self.inUseMemoryBytes = inUseMemoryBytes
        self.allocatedMemoryBytes = allocatedMemoryBytes
    }
}

/// GPU utilization and memory from the IOAccelerator registry entry
/// (`PerformanceStatistics`, same source Activity Monitor uses). Nil on
/// machines/VMs without an accelerator entry.
public final class GPUSampler {
    public init() {}

    public func sample() -> GPUSample? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var utilization: Double?
        var inUse: UInt64?
        var allocated: UInt64?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let properties = IORegistryEntryCreateCFProperty(
                service,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else { continue }

            if let value = properties["Device Utilization %"] as? NSNumber {
                utilization = max(utilization ?? 0, value.doubleValue)
            }
            if let value = properties["In use system memory"] as? NSNumber {
                inUse = (inUse ?? 0) &+ value.uint64Value
            }
            if let value = properties["Alloc system memory"] as? NSNumber {
                allocated = (allocated ?? 0) &+ value.uint64Value
            }
        }
        guard utilization != nil || inUse != nil else { return nil }
        return GPUSample(
            utilizationPercent: utilization,
            inUseMemoryBytes: inUse,
            allocatedMemoryBytes: allocated
        )
    }
}
