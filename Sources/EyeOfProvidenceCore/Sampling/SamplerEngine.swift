import Foundation

/// Owns every sampler and composes immutable `MetricsSnapshot`s.
/// Synchronous and single-threaded by design: callers schedule it on a serial
/// queue (the app) or directly (the probe CLI).
public final class SamplerEngine {
    public let topology: ChipInfo
    public let history = HistoryStore()

    private let cpuSampler: CPUSampler
    private let memorySampler: MemorySampler
    private let diskSampler = DiskSampler()
    private let batterySampler = BatterySampler()
    private let processSampler = ProcessSampler()
    private let temperatureChain: TemperatureProviderChain
    private let thermalSampler = ThermalSampler()
    private let networkSampler = NetworkSampler()
    private let selfTracker = SelfUsageTracker()
    private let profilingEnabled = ProcessInfo.processInfo.environment["EOP_PROFILE"] != nil

    /// SMC die-temperature reads cost ~4 ms per tick; they change slowly, so
    /// re-read at most this often (at 5 s cadence that is every tick; at 1 Hz
    /// every other tick). Thermal alerts use 2-minute dwells, so nothing is lost.
    private let temperatureInterval: TimeInterval = 2.0
    private var lastTemperatureReading: TemperatureReading?
    private var lastTemperatureTime: TimeInterval = -.infinity
    private let diskIOSampler = DiskIOSampler()
    private let gpuSampler = GPUSampler()
    private var lastGPUReading: GPUSample?
    private let powerReader: SMCPowerReader? = SMCPowerReader()
    private var lastSystemPowerWatts: Double?
    private var temperatureReadCount = 0

    // Cooling: SMC fan count for fanless vs fanned threshold profiles, and
    // optional fan RPMs (sampled with temperature; empty on fanless Macs).
    private let fanReader: SMCFanReader?
    public let fanCount: Int
    public let isFanless: Bool
    private var lastFanRPMs: [Int] = []

    public init(topology: ChipInfo = Topology.current()) {
        self.topology = topology
        self.cpuSampler = CPUSampler(topology: topology)
        self.memorySampler = MemorySampler(
            totalBytes: topology.memoryBytes > 0 ? topology.memoryBytes : nil
        )
        let fans = SMCFanReader()
        self.fanReader = fans
        self.fanCount = fans?.fanCount ?? 0
        // SMC unavailable or 0 fans → conservative fanless (laptop) profile.
        self.isFanless = (fans?.fanCount ?? 0) == 0
        self.temperatureChain = TemperatureProviderChain()

        // Prime tick baselines so the first real snapshot already has a delta.
        self.cpuSampler.prime()
        self.processSampler.prime()
        _ = self.selfTracker.sample()
    }

    /// Re-reads the expensive disk fields (Finder-style available capacity and
    /// Docker image size). Call when the popover opens and at most every ~60 s.
    public func refreshSlowFields() {
        diskSampler.refreshSlowFields()
    }

    public func takeSnapshot(includeProcesses: Bool = true) -> MetricsSnapshot {
        let profiling = profilingEnabled
        var lapStart = MonotonicClock.nowNs()
        var laps: [(String, Double)] = []
        func lap(_ name: String) {
            let now = MonotonicClock.nowNs()
            laps.append((name, Double(now - lapStart) / 1_000_000.0))
            lapStart = now
        }

        let now = ProcessInfo.processInfo.systemUptime
        let cpu = cpuSampler.sample()
        lap("cpu")
        let memory = memorySampler.sample()
        lap("memory")
        let disk = diskSampler.sample()
        lap("disk")
        let battery = batterySampler.sample().withSystemPower(lastSystemPowerWatts)
        lap("battery")
        let temperature: TemperatureReading?
        if now - lastTemperatureTime >= temperatureInterval {
            // GPU die sensors are read on every other temperature tick (~4 s)
            // to keep the 23 extra SMC key reads off the common path.
            let includeGPU = temperatureReadCount % 2 == 0
            temperatureReadCount += 1
            lastTemperatureReading = temperatureChain.read(includeGPU: includeGPU)
            lastFanRPMs = fanReader?.readRPMs() ?? []
            lastGPUReading = gpuSampler.sample()
            lastSystemPowerWatts = powerReader?.readSystemWatts() ?? lastSystemPowerWatts
            lastTemperatureTime = now
            temperature = lastTemperatureReading
        } else {
            temperature = lastTemperatureReading
        }
        lap("temperature")
        let thermal = thermalSampler.sample(temperature: temperature, fanRPMs: lastFanRPMs)
        let processes = includeProcesses ? processSampler.sample() : []
        lap("processes")
        let network = networkSampler.sample()
        let diskIO = diskIOSampler.sample()
        let selfUsage = selfTracker.sample()
        if profiling {
            let detail = laps.map { String(format: "%@=%.2fms", $0.0, $0.1) }.joined(separator: " ")
            FileHandle.standardError.write(Data("EOP_PROFILE \(detail)\n".utf8))
        }

        let snapshot = MetricsSnapshot(
            timestamp: Date(),
            uptime: now,
            cpu: cpu,
            memory: memory,
            thermal: thermal,
            disk: disk,
            battery: battery,
            processes: processes,
            selfUsage: selfUsage,
            network: network,
            diskIO: diskIO,
            gpu: lastGPUReading
        )
        history.record(snapshot, at: now)
        return snapshot
    }

    /// Sleeps briefly so the primed baselines produce a meaningful delta, then
    /// takes one snapshot. Used by `eye-probe`.
    public func takeSnapshotAfterBaseline(
        delaySeconds: Double = 1.0,
        includeProcesses: Bool = true
    ) -> MetricsSnapshot {
        if delaySeconds > 0 {
            Thread.sleep(forTimeInterval: delaySeconds)
        }
        return takeSnapshot(includeProcesses: includeProcesses)
    }

    public func sensorDiagnostics(from snapshot: MetricsSnapshot) -> SensorDiagnostics {
        let reading = snapshot.thermal.temperature
        let sensors = reading?.sensors ?? []
        return SensorDiagnostics(
            availableSources: temperatureChain.availableSources,
            smcKeyCount: temperatureChain.smcKeyCount,
            activeSource: reading?.source,
            cpuSensorCount: sensors.filter { $0.category.isCPU }.count,
            gpuSensorCount: sensors.filter { $0.category == .gpu }.count,
            fanCount: fanCount,
            isFanless: isFanless
        )
    }
}
