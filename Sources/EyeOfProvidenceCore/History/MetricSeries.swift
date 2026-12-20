import Foundation

public struct RollupSample: Sendable, Equatable, Codable {
    /// Start of the time bucket (seconds on the same clock as sample timestamps).
    public let bucketStart: TimeInterval
    public let mean: Double
    public let peak: Double
    public let count: Int

    public init(bucketStart: TimeInterval, mean: Double, peak: Double, count: Int) {
        self.bucketStart = bucketStart
        self.mean = mean
        self.peak = peak
        self.count = count
    }
}

/// One metric's history at three resolutions:
/// - fine: last 600 samples (~10 min at 1 Hz)
/// - ten-second rollups: last 6 h (2,160 buckets)
/// - one-minute rollups: last 24 h (1,440 buckets)
///
/// Rollups are accumulated from timestamps (not sample count), so switching
/// between 1 s and 5 s cadence, or pausing while asleep, never distorts them.
public struct MetricSeries: Sendable {
    private struct Accumulator {
        let bucketIndex: Int
        var sum: Double
        var peak: Double
        var count: Int

        init(bucketIndex: Int, value: Double) {
            self.bucketIndex = bucketIndex
            self.sum = value
            self.peak = value
            self.count = 1
        }

        mutating func add(_ value: Double) {
            sum += value
            if value > peak { peak = value }
            count += 1
        }

        var mean: Double { count > 0 ? sum / Double(count) : 0 }
    }

    public static let fineCapacity = 600
    public static let tenSecondCapacity = 2160
    public static let oneMinuteCapacity = 1440
    public static let fiveMinuteCapacity = 2016 // 7 days
    public static let tenSecondInterval: TimeInterval = 10
    public static let oneMinuteInterval: TimeInterval = 60
    public static let fiveMinuteInterval: TimeInterval = 300

    private var fineBuffer = RingBuffer<TimedValue>(capacity: MetricSeries.fineCapacity)
    private var tenSecondBuffer = RingBuffer<RollupSample>(capacity: MetricSeries.tenSecondCapacity)
    private var oneMinuteBuffer = RingBuffer<RollupSample>(capacity: MetricSeries.oneMinuteCapacity)
    private var fiveMinuteBuffer = RingBuffer<RollupSample>(capacity: MetricSeries.fiveMinuteCapacity)
    private var tenAccumulator: Accumulator?
    private var minuteAccumulator: Accumulator?
    private var fiveMinuteAccumulator: Accumulator?

    public init() {}

    public var fineValues: [TimedValue] { fineBuffer.elements }
    public var tenSecondRollups: [RollupSample] { tenSecondBuffer.elements }
    public var oneMinuteRollups: [RollupSample] { oneMinuteBuffer.elements }
    public var fiveMinuteRollups: [RollupSample] { fiveMinuteBuffer.elements }

    /// Adds persisted rollups (oldest first) into the 5-minute ring without
    /// disturbing the live accumulators.
    public mutating func restoreFiveMinuteRollups(_ rollups: [RollupSample]) {
        for rollup in rollups.sorted(by: { $0.bucketStart < $1.bucketStart }) {
            fiveMinuteBuffer.append(rollup)
        }
    }

    public mutating func record(_ value: Double, at time: TimeInterval) {
        let t = max(time, 0)
        fineBuffer.append(TimedValue(time: t, value: value))
        accumulate(value, at: t, interval: Self.tenSecondInterval, current: &tenAccumulator, buffer: &tenSecondBuffer)
        accumulate(value, at: t, interval: Self.oneMinuteInterval, current: &minuteAccumulator, buffer: &oneMinuteBuffer)
        accumulate(value, at: t, interval: Self.fiveMinuteInterval, current: &fiveMinuteAccumulator, buffer: &fiveMinuteBuffer)
    }

    /// Finalizes in-progress buckets (useful for tests and for reading the
    /// latest rollup before its bucket closes).
    public mutating func flush() {
        if let acc = tenAccumulator {
            tenSecondBuffer.append(Self.sample(from: acc, interval: Self.tenSecondInterval))
            tenAccumulator = nil
        }
        if let acc = minuteAccumulator {
            oneMinuteBuffer.append(Self.sample(from: acc, interval: Self.oneMinuteInterval))
            minuteAccumulator = nil
        }
        if let acc = fiveMinuteAccumulator {
            fiveMinuteBuffer.append(Self.sample(from: acc, interval: Self.fiveMinuteInterval))
            fiveMinuteAccumulator = nil
        }
    }

    /// Fine samples within the last `seconds` ending at `now` (inclusive).
    public func fineValues(lastSeconds seconds: TimeInterval, endingAt now: TimeInterval) -> [TimedValue] {
        let cutoff = now - seconds
        return fineBuffer.elements.filter { $0.time >= cutoff && $0.time <= now }
    }

    /// Mean of fine samples within the trailing window, or nil when empty.
    public func average(lastSeconds seconds: TimeInterval, endingAt now: TimeInterval) -> Double? {
        let values = fineValues(lastSeconds: seconds, endingAt: now)
        guard !values.isEmpty else { return nil }
        return values.reduce(0.0) { $0 + $1.value } / Double(values.count)
    }

    private func accumulate(
        _ value: Double,
        at time: TimeInterval,
        interval: TimeInterval,
        current: inout Accumulator?,
        buffer: inout RingBuffer<RollupSample>
    ) {
        let bucketIndex = Int((time / interval).rounded(.down))
        if var existing = current, existing.bucketIndex == bucketIndex {
            existing.add(value)
            current = existing
        } else {
            if let finished = current {
                buffer.append(Self.sample(from: finished, interval: interval))
            }
            current = Accumulator(bucketIndex: bucketIndex, value: value)
        }
    }

    private static func sample(from accumulator: Accumulator, interval: TimeInterval) -> RollupSample {
        RollupSample(
            bucketStart: TimeInterval(accumulator.bucketIndex) * interval,
            mean: accumulator.mean,
            peak: accumulator.peak,
            count: accumulator.count
        )
    }
}

/// Named metric histories recorded by the sampler engine. Small, in-memory,
/// no disk writes.
public final class HistoryStore {
    public var cpuTotal = MetricSeries()
    public var heatTierLoad = MetricSeries()
    public var memoryUsed = MetricSeries()
    public var memoryCompressed = MetricSeries()
    public var memoryPressure = MetricSeries()
    public var swapUsed = MetricSeries()
    public var hottestDie = MetricSeries()
    public var thermalState = MetricSeries()
    public var diskAvailable = MetricSeries()
    public var dockerImageUsed = MetricSeries()
    public var diskReadRate = MetricSeries()
    public var diskWriteRate = MetricSeries()
    public var networkRxRate = MetricSeries()
    public var networkTxRate = MetricSeries()
    public var batteryPercent = MetricSeries()
    public var chargingWatts = MetricSeries()

    public init() {}

    public func record(_ snapshot: MetricsSnapshot, at time: TimeInterval) {
        if let cpu = snapshot.cpu {
            cpuTotal.record(cpu.totalPercent, at: time)
            heatTierLoad.record(cpu.heatTierPercent, at: time)
        }
        memoryUsed.record(Double(snapshot.memory.usedBytes), at: time)
        memoryCompressed.record(Double(snapshot.memory.compressedBytes), at: time)
        memoryPressure.record(Double(Self.pressureValue(snapshot.memory.pressure)), at: time)
        swapUsed.record(Double(snapshot.memory.swapUsedBytes), at: time)
        // Series name kept for compatibility; values are the typical CPU die
        // temperature (hotter-half mean), matching what the UI headlines.
        if let die = snapshot.thermal.temperature?.typicalDieC {
            hottestDie.record(die, at: time)
        }
        thermalState.record(Double(Self.thermalValue(snapshot.thermal.state)), at: time)
        diskAvailable.record(Double(snapshot.disk.availableBytes), at: time)
        if let docker = snapshot.disk.dockerImageBytes {
            dockerImageUsed.record(Double(docker), at: time)
        }
        if let network = snapshot.network {
            networkRxRate.record(network.receivedBytesPerSecond, at: time)
            networkTxRate.record(network.sentBytesPerSecond, at: time)
        }
        if let diskIO = snapshot.diskIO {
            diskReadRate.record(diskIO.readBytesPerSecond, at: time)
            diskWriteRate.record(diskIO.writeBytesPerSecond, at: time)
        }
        if snapshot.battery.isPresent, let percent = snapshot.battery.percent {
            batteryPercent.record(percent, at: time)
            if snapshot.battery.isCharging, let watts = snapshot.battery.chargingWatts {
                chargingWatts.record(watts, at: time)
            }
        }
    }

    static func pressureValue(_ pressure: MemoryPressureLevel) -> Int {
        switch pressure {
        case .normal: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }

    static func thermalValue(_ state: ThermalStateLevel) -> Int {
        switch state {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        }
    }

    /// All series keyed by a stable name (used by SQLite history persistence).
    public func fiveMinuteSeries() -> [(name: String, series: MetricSeries)] {
        [
            ("cpuTotal", cpuTotal), ("heatTierLoad", heatTierLoad),
            ("memoryUsed", memoryUsed), ("memoryCompressed", memoryCompressed),
            ("memoryPressure", memoryPressure), ("swapUsed", swapUsed),
            ("hottestDie", hottestDie), ("thermalState", thermalState),
            ("diskAvailable", diskAvailable), ("dockerImageUsed", dockerImageUsed),
            ("diskReadRate", diskReadRate), ("diskWriteRate", diskWriteRate),
            ("networkRxRate", networkRxRate), ("networkTxRate", networkTxRate),
            ("batteryPercent", batteryPercent), ("chargingWatts", chargingWatts),
        ]
    }

    public func restoreFiveMinuteRollups(named name: String, _ rollups: [RollupSample]) {
        switch name {
        case "cpuTotal": cpuTotal.restoreFiveMinuteRollups(rollups)
        case "heatTierLoad": heatTierLoad.restoreFiveMinuteRollups(rollups)
        case "memoryUsed": memoryUsed.restoreFiveMinuteRollups(rollups)
        case "memoryCompressed": memoryCompressed.restoreFiveMinuteRollups(rollups)
        case "memoryPressure": memoryPressure.restoreFiveMinuteRollups(rollups)
        case "swapUsed": swapUsed.restoreFiveMinuteRollups(rollups)
        case "hottestDie": hottestDie.restoreFiveMinuteRollups(rollups)
        case "thermalState": thermalState.restoreFiveMinuteRollups(rollups)
        case "diskAvailable": diskAvailable.restoreFiveMinuteRollups(rollups)
        case "dockerImageUsed": dockerImageUsed.restoreFiveMinuteRollups(rollups)
        case "diskReadRate": diskReadRate.restoreFiveMinuteRollups(rollups)
        case "diskWriteRate": diskWriteRate.restoreFiveMinuteRollups(rollups)
        case "networkRxRate": networkRxRate.restoreFiveMinuteRollups(rollups)
        case "networkTxRate": networkTxRate.restoreFiveMinuteRollups(rollups)
        case "batteryPercent": batteryPercent.restoreFiveMinuteRollups(rollups)
        case "chargingWatts": chargingWatts.restoreFiveMinuteRollups(rollups)
        default: break
        }
    }
}
