import Foundation
import IOKit

public struct DiskIOSample: Sendable, Codable, Equatable {
    public let readBytesPerSecond: Double
    public let writeBytesPerSecond: Double
    public let totalReadBytes: UInt64
    public let totalWriteBytes: UInt64

    public init(readBytesPerSecond: Double, writeBytesPerSecond: Double, totalReadBytes: UInt64, totalWriteBytes: UInt64) {
        self.readBytesPerSecond = readBytesPerSecond
        self.writeBytesPerSecond = writeBytesPerSecond
        self.totalReadBytes = totalReadBytes
        self.totalWriteBytes = totalWriteBytes
    }
}

/// Host disk throughput from the block-storage drivers' cumulative byte
/// counters (`IOBlockStorageDriver` → `Statistics`), summed across drives.
public final class DiskIOSampler {
    private var previous: (read: UInt64, write: UInt64)?
    private var previousTimeNs: UInt64 = 0

    public init() {
        prime()
    }

    public func prime() {
        if let counters = Self.readCounters() {
            previous = counters
            previousTimeNs = MonotonicClock.nowNs()
        }
    }

    /// Returns nil until a previous counter snapshot exists.
    public func sample() -> DiskIOSample? {
        guard let current = Self.readCounters() else { return nil }
        let now = MonotonicClock.nowNs()
        defer {
            previous = current
            previousTimeNs = now
        }
        guard let previous, now > previousTimeNs else { return nil }
        let seconds = Double(now - previousTimeNs) / 1_000_000_000.0
        let readDelta = current.read >= previous.read ? current.read - previous.read : 0
        let writeDelta = current.write >= previous.write ? current.write - previous.write : 0
        return DiskIOSample(
            readBytesPerSecond: Double(readDelta) / seconds,
            writeBytesPerSecond: Double(writeDelta) / seconds,
            totalReadBytes: current.read,
            totalWriteBytes: current.write
        )
    }

    static func readCounters() -> (read: UInt64, write: UInt64)? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOBlockStorageDriver"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var read: UInt64 = 0
        var write: UInt64 = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let properties = IORegistryEntryCreateCFProperty(
                service,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else { continue }
            if let value = properties["Bytes (Read)"] as? NSNumber { read &+= value.uint64Value }
            if let value = properties["Bytes (Write)"] as? NSNumber { write &+= value.uint64Value }
        }
        return (read, write)
    }
}
