import Foundation

/// One CPU performance tier as reported by the kernel through
/// `hw.perflevelN.*`. Tier 0 is always the highest-performance (heat) tier.
///
/// Names differ across Apple Silicon generations — M1–M4 report
/// "Performance"/"Efficiency", M5 reports "Super"/"Efficiency" — so nothing
/// here may assume a fixed label or fixed core counts.
public struct PerformanceLevel: Sendable, Codable, Equatable {
    public let index: Int
    public let name: String
    public let physicalCores: Int
    public let logicalCores: Int

    public init(index: Int, name: String, physicalCores: Int, logicalCores: Int) {
        self.index = index
        self.name = name
        self.physicalCores = physicalCores
        self.logicalCores = logicalCores
    }
}

/// Static description of the Apple Silicon Mac we are running on.
public struct ChipInfo: Sendable, Codable, Equatable {
    /// e.g. "Mac17,3"
    public let modelIdentifier: String
    /// e.g. "Apple M5"
    public let brandString: String
    /// e.g. "27.2.1"
    public let osVersion: String
    public let logicalCores: Int
    public let physicalCores: Int
    public let memoryBytes: UInt64
    public let performanceLevels: [PerformanceLevel]

    public init(
        modelIdentifier: String,
        brandString: String,
        osVersion: String,
        logicalCores: Int,
        physicalCores: Int,
        memoryBytes: UInt64,
        performanceLevels: [PerformanceLevel]
    ) {
        self.modelIdentifier = modelIdentifier
        self.brandString = brandString
        self.osVersion = osVersion
        self.logicalCores = logicalCores
        self.physicalCores = physicalCores
        self.memoryBytes = memoryBytes
        self.performanceLevels = performanceLevels
    }

    /// The highest-performance tier. Its saturation is what heats the machine.
    public var heatTier: PerformanceLevel? {
        performanceLevels.first
    }

    /// Effective capacity of the heat tier in "one full core = 100%" units.
    public var heatTierCapacityPercent: Double {
        Double(heatTier?.logicalCores ?? logicalCores) * 100.0
    }

    public var memoryGiB: Double {
        Double(memoryBytes) / 1_073_741_824.0
    }
}
