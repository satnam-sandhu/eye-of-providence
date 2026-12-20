import Foundation

public enum StatusLevel: Int, Sendable, Codable, CaseIterable, Comparable {
    case normal = 0
    case elevated = 1
    case high = 2

    public static func < (lhs: StatusLevel, rhs: StatusLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct TileStatus: Sendable, Equatable {
    public let level: StatusLevel
    public let word: String

    public init(level: StatusLevel, word: String) {
        self.level = level
        self.word = word
    }

    public static let normal = TileStatus(level: .normal, word: "Normal")
}

public struct StatusSet: Sendable, Equatable {
    public let cpu: TileStatus
    public let memory: TileStatus
    public let thermal: TileStatus
    public let disk: TileStatus

    public init(cpu: TileStatus, memory: TileStatus, thermal: TileStatus, disk: TileStatus) {
        self.cpu = cpu
        self.memory = memory
        self.thermal = thermal
        self.disk = disk
    }

    public var worst: StatusLevel {
        max(cpu.level, memory.level, thermal.level, disk.level)
    }

    public static let allNormal = StatusSet(cpu: .normal, memory: .normal, thermal: .normal, disk: .normal)
}

public struct StatusThresholds: Sendable, Equatable {
    /// A condition must hold this long to turn elevated/high.
    public var escalateDwell: TimeInterval = 15
    /// A condition must stay below this long to clear.
    public var clearDwell: TimeInterval = 60

    // CPU: 1-minute average of the heat tier (tier 0) utilization.
    public var cpuElevated: Double = 50
    public var cpuHigh: Double = 85

    // Thermal: OS state plus the typical CPU die temperature (hotter-half mean
    // of the die sensors). Fanless laptops use stricter die thresholds; fanned
    // machines get extra headroom. The OS thermalState `serious`/`critical`
    // remains the primary "high" signal: Apple Silicon routinely sits at
    // 85–100 °C on the die while macOS still reports `fair`/`nominal`.
    public var thermalElevatedDieFanless: Double = 82
    public var thermalHighDieFanless: Double = 100
    public var thermalElevatedDieFanned: Double = 90
    public var thermalHighDieFanned: Double = 104

    // Disk: free capacity thresholds (decimal bytes) and fraction.
    public var diskElevatedFreeBytes: UInt64 = 15_000_000_000
    public var diskHighFreeBytes: UInt64 = 5_000_000_000
    public var diskElevatedFreeFraction: Double = 0.10

    public init() {}
}

/// Dwell/hysteresis state machine for one tile.
public struct DwellState: Sendable, Equatable {
    public private(set) var stable: StatusLevel
    private var pending: StatusLevel?
    private var pendingSince: TimeInterval?

    public init(stable: StatusLevel = .normal) {
        self.stable = stable
    }

    public mutating func update(
        raw: StatusLevel,
        at time: TimeInterval,
        thresholds: StatusThresholds,
        bypassDwell: Bool = false
    ) -> StatusLevel {
        if bypassDwell {
            stable = raw
            pending = nil
            pendingSince = nil
            return stable
        }
        if raw == stable {
            pending = nil
            pendingSince = nil
            return stable
        }
        let dwell = raw > stable ? thresholds.escalateDwell : thresholds.clearDwell
        if pending == raw, let since = pendingSince, time - since >= dwell {
            stable = raw
            pending = nil
            pendingSince = nil
        } else if pending != raw {
            pending = raw
            pendingSince = time
        }
        return stable
    }
}

/// Turns raw readings into stable tile states with dwell and hysteresis.
public final class StatusEngine {
    public var thresholds: StatusThresholds

    private var cpuDwell = DwellState()
    private var memoryDwell = DwellState()
    private var thermalDwell = DwellState()
    private var diskDwell = DwellState()

    public init(thresholds: StatusThresholds = StatusThresholds()) {
        self.thresholds = thresholds
    }

    public static func cpuLevel(heatTierPercent: Double, thresholds: StatusThresholds = StatusThresholds()) -> StatusLevel {
        if heatTierPercent > thresholds.cpuHigh { return .high }
        if heatTierPercent >= thresholds.cpuElevated { return .elevated }
        return .normal
    }

    public static func memoryLevel(pressure: MemoryPressureLevel) -> StatusLevel {
        switch pressure {
        case .normal: return .normal
        case .warning: return .elevated
        case .critical: return .high
        }
    }

    public static func thermalLevel(
        state: ThermalStateLevel,
        hottestDieC: Double?,
        isFanless: Bool = true,
        thresholds: StatusThresholds = StatusThresholds()
    ) -> StatusLevel {
        var level: StatusLevel = .normal
        switch state {
        case .nominal: level = .normal
        case .fair: level = .elevated
        case .serious, .critical: level = .high
        }
        if let die = hottestDieC {
            let elevatedDie = isFanless ? thresholds.thermalElevatedDieFanless : thresholds.thermalElevatedDieFanned
            let highDie = isFanless ? thresholds.thermalHighDieFanless : thresholds.thermalHighDieFanned
            if die >= highDie {
                level = .high
            } else if die >= elevatedDie {
                level = max(level, .elevated)
            }
        }
        return level
    }

    public static func diskLevel(
        availableBytes: UInt64,
        totalBytes: UInt64,
        thresholds: StatusThresholds = StatusThresholds()
    ) -> StatusLevel {
        if availableBytes < thresholds.diskHighFreeBytes { return .high }
        if availableBytes < thresholds.diskElevatedFreeBytes { return .elevated }
        if totalBytes > 0, Double(availableBytes) / Double(totalBytes) < thresholds.diskElevatedFreeFraction {
            return .elevated
        }
        return .normal
    }

    /// Advances all four state machines by one snapshot.
    public func step(
        at time: TimeInterval,
        snapshot: MetricsSnapshot,
        heatTierAverage1m: Double?,
        isFanless: Bool = true
    ) -> StatusSet {
        let cpuRaw = Self.cpuLevel(
            heatTierPercent: heatTierAverage1m ?? snapshot.cpu?.heatTierPercent ?? 0,
            thresholds: thresholds
        )
        let cpuStable = cpuDwell.update(raw: cpuRaw, at: time, thresholds: thresholds)

        let memoryRaw = Self.memoryLevel(pressure: snapshot.memory.pressure)
        let memoryStable = memoryDwell.update(
            raw: memoryRaw,
            at: time,
            thresholds: thresholds,
            bypassDwell: memoryRaw == .high
        )

        let thermalRaw = Self.thermalLevel(
            state: snapshot.thermal.state,
            hottestDieC: snapshot.thermal.temperature?.typicalDieC,
            isFanless: isFanless,
            thresholds: thresholds
        )
        let thermalStable = thermalDwell.update(raw: thermalRaw, at: time, thresholds: thresholds)

        let diskRaw = Self.diskLevel(
            availableBytes: snapshot.disk.availableBytes,
            totalBytes: snapshot.disk.totalBytes,
            thresholds: thresholds
        )
        let diskStable = diskDwell.update(raw: diskRaw, at: time, thresholds: thresholds)

        return StatusSet(
            cpu: TileStatus(level: cpuStable, word: Self.cpuWord(cpuStable)),
            memory: TileStatus(level: memoryStable, word: snapshot.memory.pressure.displayName),
            thermal: TileStatus(level: thermalStable, word: snapshot.thermal.state.displayName),
            disk: TileStatus(level: diskStable, word: Self.diskWord(diskStable))
        )
    }

    private static func cpuWord(_ level: StatusLevel) -> String {
        switch level {
        case .normal: return "Normal"
        case .elevated: return "Loaded"
        case .high: return "Heavy"
        }
    }

    private static func diskWord(_ level: StatusLevel) -> String {
        switch level {
        case .normal: return "Normal"
        case .elevated: return "Getting tight"
        case .high: return "Low"
        }
    }
}
