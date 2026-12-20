import Foundation

/// Which temperature sources initialized and answered on this machine.
public struct SensorDiagnostics: Sendable, Codable, Equatable {
    public let availableSources: [String]
    public let smcKeyCount: Int
    public let activeSource: String?
    public let cpuSensorCount: Int
    public let gpuSensorCount: Int
    /// SMC `FNum` (0 on fanless Macs). Missing SMC is treated as fanless.
    public let fanCount: Int
    public let isFanless: Bool

    public init(
        availableSources: [String],
        smcKeyCount: Int,
        activeSource: String?,
        cpuSensorCount: Int,
        gpuSensorCount: Int,
        fanCount: Int = 0,
        isFanless: Bool = true
    ) {
        self.availableSources = availableSources
        self.smcKeyCount = smcKeyCount
        self.activeSource = activeSource
        self.cpuSensorCount = cpuSensorCount
        self.gpuSensorCount = gpuSensorCount
        self.fanCount = fanCount
        self.isFanless = isFanless
    }
}

/// Trimmed, serializable summary of one snapshot for `eye-probe`.
public struct SampleReport: Sendable, Codable {
    public let timestamp: String
    public let uptimeSeconds: Double
    public let cpu: CPUSample?
    public let memory: MemorySample
    public let thermal: ThermalSample
    public let disk: DiskSample
    public let battery: BatterySample
    public let topCPU: [ProcessSample]
    public let topMemory: [ProcessSample]
    public let selfUsage: SelfUsage?
    public let network: NetworkSample?
    public let diskIO: DiskIOSample?
    public let gpu: GPUSample?

    /// `excludingPID` drops one process (e.g. the app itself) from the top
    /// lists so diagnostics copied from the app don't list the app as a culprit.
    public init(snapshot: MetricsSnapshot, topCPU: Int = 8, topMemory: Int = 5, excludingPID: Int32? = nil) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.timestamp = formatter.string(from: snapshot.timestamp)
        self.uptimeSeconds = snapshot.uptime
        self.cpu = snapshot.cpu
        self.memory = snapshot.memory
        self.thermal = snapshot.thermal
        self.disk = snapshot.disk
        self.battery = snapshot.battery
        let processes = excludingPID.map { pid in snapshot.processes.filter { $0.pid != pid } } ?? snapshot.processes
        let rankedCPU = processes
            .filter { $0.cpuPercent >= 0.05 }
            .sorted { $0.cpuPercent != $1.cpuPercent ? $0.cpuPercent > $1.cpuPercent : $0.residentBytes > $1.residentBytes }
            .prefix(topCPU)
        let rankedMemory = processes
            .sorted { $0.residentBytes != $1.residentBytes ? $0.residentBytes > $1.residentBytes : $0.cpuPercent > $1.cpuPercent }
            .prefix(topMemory)
        self.topCPU = Array(rankedCPU)
        self.topMemory = Array(rankedMemory)
        self.selfUsage = snapshot.selfUsage
        self.network = snapshot.network
        self.diskIO = snapshot.diskIO
        self.gpu = snapshot.gpu
    }
}

/// Self-overhead measured over a `--watch` run.
public struct WatchReport: Sendable, Codable {
    public let durationSeconds: Double
    public let samples: Int
    public let selfCPUPercent: Double
    public let peakResidentBytes: UInt64

    public init(durationSeconds: Double, samples: Int, selfCPUPercent: Double, peakResidentBytes: UInt64) {
        self.durationSeconds = durationSeconds
        self.samples = samples
        self.selfCPUPercent = selfCPUPercent
        self.peakResidentBytes = peakResidentBytes
    }
}
