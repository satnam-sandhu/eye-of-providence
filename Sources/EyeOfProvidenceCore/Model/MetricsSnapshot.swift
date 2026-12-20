import Foundation

public struct SelfUsage: Sendable, Codable, Equatable {
    /// CPU used by this app, where 100% = one fully busy core.
    public let cpuPercent: Double
    /// Physical memory footprint (private + compressed + IOKit mappings), the
    /// number macOS considers "memory used" for this process.
    public let footprintBytes: UInt64

    public init(cpuPercent: Double, footprintBytes: UInt64) {
        self.cpuPercent = cpuPercent
        self.footprintBytes = footprintBytes
    }
}

/// Complete immutable reading produced by the sampler engine.
public struct MetricsSnapshot: Sendable, Codable {
    public let timestamp: Date
    /// Monotonic uptime in seconds (basis for history timestamps).
    public let uptime: TimeInterval
    public let cpu: CPUSample?
    public let memory: MemorySample
    public let thermal: ThermalSample
    public let disk: DiskSample
    public let battery: BatterySample
    /// Every readable process; empty when process sampling was skipped.
    public let processes: [ProcessSample]
    public let selfUsage: SelfUsage?
    /// Host network throughput (nil on the very first sample).
    public let network: NetworkSample?
    /// Host disk throughput (nil on the very first sample).
    public let diskIO: DiskIOSample?
    /// GPU utilization and memory (nil when no accelerator entry is present).
    public let gpu: GPUSample?

    public init(
        timestamp: Date,
        uptime: TimeInterval,
        cpu: CPUSample?,
        memory: MemorySample,
        thermal: ThermalSample,
        disk: DiskSample,
        battery: BatterySample,
        processes: [ProcessSample],
        selfUsage: SelfUsage?,
        network: NetworkSample? = nil,
        diskIO: DiskIOSample? = nil,
        gpu: GPUSample? = nil
    ) {
        self.timestamp = timestamp
        self.uptime = uptime
        self.cpu = cpu
        self.memory = memory
        self.thermal = thermal
        self.disk = disk
        self.battery = battery
        self.processes = processes
        self.selfUsage = selfUsage
        self.network = network
        self.diskIO = diskIO
        self.gpu = gpu
    }

    public func topByCPU(_ limit: Int) -> [ProcessSample] {
        processes
            .filter { $0.cpuPercent >= 0.05 }
            .sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.residentBytes > rhs.residentBytes
            }
            .prefix(limit)
            .map { $0 }
    }

    public func topByMemory(_ limit: Int) -> [ProcessSample] {
        processes
            .sorted { lhs, rhs in
                if lhs.residentBytes != rhs.residentBytes { return lhs.residentBytes > rhs.residentBytes }
                return lhs.cpuPercent > rhs.cpuPercent
            }
            .prefix(limit)
            .map { $0 }
    }
}
