import Darwin
import Foundation

/// Raw per-core CPU ticks from `host_processor_info`.
/// Order matches `CPU_STATE_USER`, `CPU_STATE_SYSTEM`, `CPU_STATE_IDLE`, `CPU_STATE_NICE`.
public struct CPUTicks: Sendable, Equatable {
    public var user: UInt64
    public var system: UInt64
    public var idle: UInt64
    public var nice: UInt64

    public init(user: UInt64 = 0, system: UInt64 = 0, idle: UInt64 = 0, nice: UInt64 = 0) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    public var total: UInt64 { user &+ system &+ idle &+ nice }
}

public struct TierUsage: Sendable, Codable, Equatable {
    public let index: Int
    public let name: String
    public let logicalCores: Int
    /// Average utilization of this tier's cores (0–100).
    public let usagePercent: Double

    public init(index: Int, name: String, logicalCores: Int, usagePercent: Double) {
        self.index = index
        self.name = name
        self.logicalCores = logicalCores
        self.usagePercent = usagePercent
    }
}

public struct LoadAverage: Sendable, Codable, Equatable {
    public let one: Double
    public let five: Double
    public let fifteen: Double

    public init(one: Double, five: Double, fifteen: Double) {
        self.one = one
        self.five = five
        self.fifteen = fifteen
    }

    public static let zero = LoadAverage(one: 0, five: 0, fifteen: 0)
}

/// One CPU reading. `totalPercent` is 0–100 normalized across all cores (like
/// Activity Monitor's overall figure). `perCorePercent` entries use the same
/// 0–100 per-core scale. `heatTierPercent` is the average utilization of the
/// highest-performance tier (tier 0) — the signal behind the thermal verdict.
public struct CPUSample: Sendable, Codable, Equatable {
    public let totalPercent: Double
    public let perCorePercent: [Double]
    public let tiers: [TierUsage]
    public let heatTierPercent: Double
    public let loadAverage: LoadAverage

    public init(
        totalPercent: Double,
        perCorePercent: [Double],
        tiers: [TierUsage],
        heatTierPercent: Double,
        loadAverage: LoadAverage = .zero
    ) {
        self.totalPercent = totalPercent
        self.perCorePercent = perCorePercent
        self.tiers = tiers
        self.heatTierPercent = heatTierPercent
        self.loadAverage = loadAverage
    }
}

/// Samples cumulative CPU ticks via Mach and publishes deltas.
public final class CPUSampler {
    private let topology: ChipInfo
    private var previous: [CPUTicks]?

    public init(topology: ChipInfo) {
        self.topology = topology
    }

    /// Captures a baseline without producing a reading, so the first
    /// `sample()` after a short delay already has a delta.
    public func prime() {
        previous = Self.readTicks()
    }

    /// Returns nil on the very first call (no baseline yet).
    public func sample() -> CPUSample? {
        guard let ticks = Self.readTicks() else { return nil }
        defer { previous = ticks }
        guard let previous, previous.count == ticks.count, !ticks.isEmpty else { return nil }
        let load = Self.loadAverage()
        return Self.compute(previous: previous, current: ticks, topology: topology, loadAverage: load)
    }

    /// Pure delta math, unit-testable with synthetic tick fixtures.
    public static func compute(
        previous: [CPUTicks],
        current: [CPUTicks],
        topology: ChipInfo,
        loadAverage: LoadAverage = .zero
    ) -> CPUSample {
        let coreCount = min(previous.count, current.count)
        var perCore: [Double] = []
        perCore.reserveCapacity(coreCount)
        var totalBusy: UInt64 = 0
        var totalTicks: UInt64 = 0

        for index in 0..<coreCount {
            let before = previous[index]
            let after = current[index]
            let user = after.user >= before.user ? after.user - before.user : 0
            let system = after.system >= before.system ? after.system - before.system : 0
            let idle = after.idle >= before.idle ? after.idle - before.idle : 0
            let nice = after.nice >= before.nice ? after.nice - before.nice : 0
            let all = user &+ system &+ idle &+ nice
            let busy = user &+ system &+ nice
            perCore.append(all > 0 ? Double(busy) / Double(all) * 100.0 : 0.0)
            totalBusy &+= busy
            totalTicks &+= all
        }

        let totalPercent = totalTicks > 0 ? Double(totalBusy) / Double(totalTicks) * 100.0 : 0.0

        // Map logical cores onto performance tiers in order. The kernel lists
        // the highest-performance cluster first, matching perflevel0.
        var tiers: [TierUsage] = []
        var offset = 0
        for level in topology.performanceLevels {
            guard offset < coreCount else { break }
            let end = min(offset + max(level.logicalCores, 1), coreCount)
            let slice = perCore[offset..<end]
            let average = slice.isEmpty ? 0.0 : slice.reduce(0, +) / Double(slice.count)
            tiers.append(
                TierUsage(
                    index: level.index,
                    name: level.name,
                    logicalCores: slice.count,
                    usagePercent: average
                )
            )
            offset = end
        }
        if offset < coreCount {
            // Cores beyond declared perflevels (unexpected) join a generic tier
            // and never get silently dropped.
            let slice = perCore[offset..<coreCount]
            let average = slice.reduce(0, +) / Double(slice.count)
            tiers.append(
                TierUsage(index: tiers.count, name: "Other", logicalCores: slice.count, usagePercent: average)
            )
        }

        let heatTierPercent = tiers.first?.usagePercent ?? totalPercent
        return CPUSample(
            totalPercent: totalPercent,
            perCorePercent: perCore,
            tiers: tiers,
            heatTierPercent: heatTierPercent,
            loadAverage: loadAverage
        )
    }

    private static func loadAverage() -> LoadAverage {
        var loads = [Double](repeating: 0, count: 3)
        let count = getloadavg(&loads, 3)
        guard count == 3 else { return .zero }
        return LoadAverage(one: loads[0], five: loads[1], fifteen: loads[2])
    }

    private static func readTicks() -> [CPUTicks]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &info,
            &infoCount
        )
        guard result == KERN_SUCCESS, let info, cpuCount > 0 else { return nil }
        defer {
            let size = vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), size)
        }

        let loads = info.withMemoryRebound(
            to: processor_cpu_load_info_data_t.self,
            capacity: Int(cpuCount)
        ) { pointer in
            Array(UnsafeBufferPointer(start: pointer, count: Int(cpuCount)))
        }

        return loads.map { load in
            CPUTicks(
                user: UInt64(load.cpu_ticks.0),
                system: UInt64(load.cpu_ticks.1),
                idle: UInt64(load.cpu_ticks.2),
                nice: UInt64(load.cpu_ticks.3)
            )
        }
    }
}
