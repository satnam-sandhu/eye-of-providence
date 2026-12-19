import Darwin
import EyeOfProvidenceCore
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.contains("--help") || arguments.contains("-h") {
    print(
        """
        eye-probe — Eye of Providence diagnostics

        USAGE
          eye-probe [--json] [--watch <seconds>] [--interval <ms>] [--quiet]
                    [--docker] [--help]

        Takes one live sample after a 1 s baseline: CPU (per core/tier),
        memory, thermal + die temperatures (SMC → HID fallback), disk,
        battery, top processes and self-overhead.

        --watch <seconds>  Sample repeatedly for N seconds and report this
                           tool's own CPU and physical memory footprint against
                           the < 0.5% / < 60 MB budget.
        --interval <ms>    Sampling interval for --watch (default 1000).
        --quiet            Do not print a line per watch tick.
        --docker           Also probe the local Docker Engine socket, list
                           running containers and stream one stats reading
                           per container (~2.5 s).

        Prints chip topology, performance tiers and sensor-provider
        diagnostics for this Mac. Run it on any Apple Silicon machine to
        check portability.
        """
    )
    exit(0)
}

let jsonMode = arguments.contains("--json")
let quiet = arguments.contains("--quiet")
var watchSeconds = 0
if let index = arguments.firstIndex(of: "--watch"), index + 1 < arguments.count {
    watchSeconds = max(0, Int(arguments[index + 1]) ?? 0)
}
var intervalMilliseconds = 1000
if let index = arguments.firstIndex(of: "--interval"), index + 1 < arguments.count {
    intervalMilliseconds = max(100, Int(arguments[index + 1]) ?? 1000)
}

func processCPUTimeNs() -> UInt64 {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
    let user = UInt64(usage.ru_utime.tv_sec) * 1_000_000_000 &+ UInt64(usage.ru_utime.tv_usec) * 1_000
    let system = UInt64(usage.ru_stime.tv_sec) * 1_000_000_000 &+ UInt64(usage.ru_stime.tv_usec) * 1_000
    return user &+ system
}

func compactLine(_ snapshot: MetricsSnapshot) -> String {
    let cpu = snapshot.cpu.map { String(format: "cpu %5.1f%% heat %5.1f%%", $0.totalPercent, $0.heatTierPercent) } ?? "cpu  (baseline)"
    let mem = String(
        format: "mem %4.1f/%4.1f GiB %@",
        Double(snapshot.memory.usedBytes) / 1_073_741_824.0,
        Double(snapshot.memory.totalBytes) / 1_073_741_824.0,
        snapshot.memory.pressure.displayName
    )
    let temp = snapshot.thermal.temperature?.hottestDieC.map { String(format: "%.1f°C", $0) } ?? "—"
    let selfCPU = snapshot.selfUsage.map { String(format: "self %.2f%% %.1f MB", $0.cpuPercent, Double($0.footprintBytes) / 1_048_576.0) } ?? ""
    return "\(cpu) · \(mem) · \(temp) · \(selfCPU)"
}

let engine = SamplerEngine()

var snapshot: MetricsSnapshot
var watchReport: WatchReport?

if watchSeconds > 0 {
    let wallStart = MonotonicClock.nowNs()
    let cpuStart = processCPUTimeNs()
    var peakResident: UInt64 = 0
    var samples = 0
    var last: MetricsSnapshot?
    let intervalMicroseconds = UInt32(intervalMilliseconds) * 1_000
    let totalTicks = max(1, Int((Double(watchSeconds) * 1000.0 / Double(intervalMilliseconds)).rounded()))

    for tick in 1...totalTicks {
        if Task.isCancelled { break }
        usleep(intervalMicroseconds)
        let snap = engine.takeSnapshot()
        samples += 1
        peakResident = max(peakResident, snap.selfUsage?.footprintBytes ?? 0)
        last = snap
        if !jsonMode && !quiet {
            let seconds = Double(tick * intervalMilliseconds) / 1000.0
            print(String(format: "t=%5.1fs  %@", seconds, compactLine(snap)))
        }
    }

    let wallNs = MonotonicClock.nowNs() - wallStart
    let cpuNs = processCPUTimeNs() - cpuStart
    let cpuPercent = wallNs > 0 ? Double(cpuNs) / Double(wallNs) * 100.0 : 0
    watchReport = WatchReport(
        durationSeconds: Double(wallNs) / 1_000_000_000.0,
        samples: samples,
        selfCPUPercent: cpuPercent,
        peakResidentBytes: peakResident
    )
    snapshot = last ?? engine.takeSnapshot(includeProcesses: false)
    if !jsonMode { print("") }
} else {
    snapshot = engine.takeSnapshotAfterBaseline(delaySeconds: 1.0)
}

let dockerProbe: DockerProbe? = arguments.contains("--docker") ? DockerProbe.collect() : nil

let report = ProbeReport(
    milestone: "M3",
    topology: engine.topology,
    privateSensorCapabilities: PrivateSensors.capabilities,
    notes: [
        "All samplers run in-process via Mach, sysctl, libproc, IOKit and AppleSMC/IOHID; no subprocesses.",
        "Temperature provider chain: curated SMC die keys → IOHID temperature services → thermalState only.",
        "Docker Engine API is queried directly over the user's Unix socket; per-container stats stream only while the popover is open.",
    ],
    sensors: engine.sensorDiagnostics(from: snapshot),
    sample: SampleReport(snapshot: snapshot),
    watch: watchReport,
    docker: dockerProbe
)

if jsonMode {
    do {
        print(try report.jsonString())
    } catch {
        FileHandle.standardError.write(Data("eye-probe: failed to encode report: \(error)\n".utf8))
        exit(1)
    }
} else {
    print(report.textDescription())
}
