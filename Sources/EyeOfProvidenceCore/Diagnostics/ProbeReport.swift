import CPrivateSensors
import Foundation

/// Output of `eye-probe`. Kept Codable so reports from different Macs
/// (e.g. M5 Air and M1) can be diffed and archived.
public struct ProbeReport: Sendable, Codable {
    public let tool: String
    public let milestone: String
    public let topology: ChipInfo
    public let privateSensorCapabilities: UInt32
    public let notes: [String]
    public let sensors: SensorDiagnostics?
    public let sample: SampleReport?
    public let watch: WatchReport?
    public let docker: DockerProbe?

    public init(
        tool: String = "eye-probe",
        milestone: String,
        topology: ChipInfo,
        privateSensorCapabilities: UInt32,
        notes: [String],
        sensors: SensorDiagnostics? = nil,
        sample: SampleReport? = nil,
        watch: WatchReport? = nil,
        docker: DockerProbe? = nil
    ) {
        self.tool = tool
        self.milestone = milestone
        self.topology = topology
        self.privateSensorCapabilities = privateSensorCapabilities
        self.notes = notes
        self.sensors = sensors
        self.sample = sample
        self.watch = watch
        self.docker = docker
    }

    public func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }

    public func textDescription() -> String {
        var lines: [String] = []
        lines.append("eye-probe · \(milestone)")
        lines.append("")
        lines.append("Machine")
        lines.append("  model            \(topology.modelIdentifier)")
        lines.append("  chip             \(topology.brandString)")
        lines.append("  macOS            \(topology.osVersion)")
        lines.append(
            String(
                format: "  memory           %.1f GiB (%llu bytes)",
                topology.memoryGiB,
                topology.memoryBytes
            )
        )
        lines.append("  cores            \(topology.physicalCores) physical / \(topology.logicalCores) logical")
        lines.append("")
        lines.append("Performance levels")
        if topology.performanceLevels.isEmpty {
            lines.append("  (none reported)")
        } else {
            for level in topology.performanceLevels {
                let marker = level.index == 0 ? " (heat tier)" : ""
                lines.append(
                    "  tier \(level.index)  \(level.name.padding(toLength: 12, withPad: " ", startingAt: 0))"
                        + "\(level.physicalCores) physical / \(level.logicalCores) logical\(marker)"
                )
            }
        }

        lines.append("")
        lines.append("Private sensor backends")
        let bitNames = ["SMC", "HID", "IOReport"]
        var wired: [String] = []
        for bit in 0..<bitNames.count where privateSensorCapabilities & (1 << bit) != 0 {
            wired.append(bitNames[bit])
        }
        let wiredText = wired.isEmpty ? "none" : wired.joined(separator: " + ")
        lines.append(
            String(
                format: "  capabilities     0x%08X (%@)",
                privateSensorCapabilities,
                wiredText
            )
        )

        if let sensors {
            lines.append("")
            lines.append("Sensors")
            lines.append("  configured       \(sensors.availableSources.isEmpty ? "none" : sensors.availableSources.joined(separator: ", "))")
            lines.append("  SMC keys         \(sensors.smcKeyCount)")
            lines.append("  active source    \(sensors.activeSource ?? "none (thermalState only)")")
            lines.append("  CPU die sensors  \(sensors.cpuSensorCount)")
            lines.append("  GPU sensors      \(sensors.gpuSensorCount)")
            lines.append("  cooling          \(sensors.isFanless ? "fanless (SMC FNum = 0) → fanless thermal profile" : "\(sensors.fanCount) fan(s) → fanned thermal profile")")
        }

        if let sample {
            lines.append("")
            lines.append("Sample")
            if let cpu = sample.cpu {
                lines.append(
                    String(
                        format: "  cpu              total %.1f%% · heat tier %.1f%% · load %.2f / %.2f / %.2f",
                        cpu.totalPercent,
                        cpu.heatTierPercent,
                        cpu.loadAverage.one,
                        cpu.loadAverage.five,
                        cpu.loadAverage.fifteen
                    )
                )
                let tierText = cpu.tiers
                    .map { String(format: "%@ ×%d %.1f%%", $0.name, $0.logicalCores, $0.usagePercent) }
                    .joined(separator: "  ·  ")
                lines.append("  tiers            \(tierText)")
                let coreText = cpu.perCorePercent.map { String(format: "%.0f", $0) }.joined(separator: " ")
                lines.append("  per core         [\(coreText)]")
            } else {
                lines.append("  cpu              (no baseline yet)")
            }

            let memory = sample.memory
            lines.append(
                String(
                    format: "  memory           used %.1f of %.1f GiB · pressure %@ (raw %@) · swap %.2f of %.2f GiB",
                    bytesToGiB(memory.usedBytes),
                    bytesToGiB(memory.totalBytes),
                    memory.pressure.displayName,
                    memory.pressureRawValue.map(String.init) ?? "n/a",
                    bytesToGiB(memory.swapUsedBytes),
                    bytesToGiB(memory.swapTotalBytes)
                )
            )
            lines.append(
                String(
                    format: "  memory detail    app %.1f · wired %.1f · compressed %.1f · cached %.1f · free %.1f GiB",
                    bytesToGiB(memory.appBytes),
                    bytesToGiB(memory.wiredBytes),
                    bytesToGiB(memory.compressedBytes),
                    bytesToGiB(memory.cachedBytes),
                    bytesToGiB(memory.freeBytes)
                )
            )

            let thermal = sample.thermal
            var thermalParts = ["state \(thermal.state.displayName)"]
            thermalParts.append("pressure level \(thermal.pressureLevel.map(String.init) ?? "n/a")")
            if let temp = thermal.temperature {
                thermalParts.append(
                    String(
                        format: "%@ %.1f°C typical (hotter-half mean; hottest %.1f°C, avg %.1f°C, %d sensors)",
                        temp.source,
                        temp.typicalDieC ?? temp.hottestDieC ?? 0,
                        temp.hottestDieC ?? 0,
                        temp.averageCPUDieC ?? 0,
                        temp.sensors.filter { $0.category.isCPU }.count
                    )
                )
                if let gpu = temp.typicalGPUDieC {
                    thermalParts.append(String(format: "GPU die %.1f°C typical (hottest %.1f°C)", gpu, temp.gpuHottestC ?? gpu))
                }
            } else {
                thermalParts.append("no temperature sensor")
            }
            lines.append("  thermal          \(thermalParts.joined(separator: " · "))")

            let disk = sample.disk
            var diskLine = String(
                format: "  disk             %.1f of %.1f GiB free (strict %.1f GiB)",
                bytesToGiB(disk.availableBytes),
                bytesToGiB(disk.totalBytes),
                bytesToGiB(disk.strictFreeBytes)
            )
            if let docker = disk.dockerImageBytes {
                diskLine += String(format: " · Docker image %.1f GiB", bytesToGiB(docker))
            }
            lines.append(diskLine)

            let battery = sample.battery
            if battery.isPresent {
                var parts: [String] = []
                if let percent = battery.percent { parts.append(String(format: "%.0f%%", percent)) }
                if battery.isCharging { parts.append("charging") } else if battery.isOnAC == true { parts.append("on AC") } else { parts.append("on battery") }
                if let watts = battery.chargingWatts { parts.append(String(format: "%.1f W into battery", watts)) }
                if let watts = battery.adapterWatts { parts.append(String(format: "adapter %.0f W", watts)) }
                if let system = battery.systemPowerWatts { parts.append(String(format: "system %.1f W", system)) }
                if let minutes = battery.timeRemainingMinutes { parts.append("\(minutes) min") }
                lines.append("  battery          \(parts.joined(separator: " · "))")
            } else {
                lines.append("  battery          none (desktop or unavailable)")
            }

            if let network = sample.network {
                lines.append(
                    String(
                        format: "  network          ↓ %.2f MB/s · ↑ %.2f MB/s (all non-loopback interfaces)",
                        network.receivedBytesPerSecond / 1_000_000.0,
                        network.sentBytesPerSecond / 1_000_000.0
                    )
                )
            }

            if let diskIO = sample.diskIO {
                lines.append(
                    String(
                        format: "  disk I/O         read %.2f MB/s · write %.2f MB/s (block-storage drivers)",
                        diskIO.readBytesPerSecond / 1_000_000.0,
                        diskIO.writeBytesPerSecond / 1_000_000.0
                    )
                )
            }

            if let gpu = sample.gpu, let utilization = gpu.utilizationPercent {
                var text = String(format: "  gpu              %.0f%% utilization", utilization)
                if let inUse = gpu.inUseMemoryBytes { text += String(format: " · in use %.0f MB", Double(inUse) / 1_048_576.0) }
                if let allocated = gpu.allocatedMemoryBytes { text += String(format: " · allocated %.1f GB", Double(allocated) / 1_000_000_000.0) }
                lines.append(text)
            }

            if let selfUsage = sample.selfUsage {
                lines.append(
                    String(
                        format: "  self             cpu %.2f%% of one core · footprint %.1f MB",
                        selfUsage.cpuPercent,
                        Double(selfUsage.footprintBytes) / 1_048_576.0
                    )
                )
            }

            lines.append("  top CPU processes")
            if sample.topCPU.isEmpty {
                lines.append("    (none sampled)")
            }
            for process in sample.topCPU {
                lines.append(
                    String(
                        format: "    %-32@ pid %-6d %6.1f%%  %8.1f MB",
                        String(process.name.prefix(32)) as NSString,
                        process.pid,
                        process.cpuPercent,
                        Double(process.residentBytes) / 1_048_576.0
                    )
                )
            }
            lines.append("  top memory processes")
            for process in sample.topMemory {
                lines.append(
                    String(
                        format: "    %-32@ pid %-6d %6.1f%%  %8.1f MB",
                        String(process.name.prefix(32)) as NSString,
                        process.pid,
                        process.cpuPercent,
                        Double(process.residentBytes) / 1_048_576.0
                    )
                )
            }
        }

        if let watch {
            lines.append("")
            lines.append("Self-overhead (watch)")
            lines.append(
                String(
                    format: "  duration         %.1f s · %d samples",
                    watch.durationSeconds,
                    watch.samples
                )
            )
            let cpuStatus = watch.selfCPUPercent < 0.5 ? "within" : "OVER"
            let rssStatus = watch.peakResidentBytes < 60 * 1_048_576 ? "within" : "OVER"
            lines.append(
                String(
                    format: "  cpu              %.2f%% of one core (%@ < 0.5%% budget)",
                    watch.selfCPUPercent,
                    cpuStatus
                )
            )
            lines.append(
                String(
                    format: "  peak footprint   %.1f MB (%@ < 60 MB budget)",
                    Double(watch.peakResidentBytes) / 1_048_576.0,
                    rssStatus
                )
            )
        }

        if let docker {
            lines.append("")
            lines.append("Docker")
            if let socketPath = docker.socketPath {
                lines.append("  socket           \(socketPath)")
                lines.append("  engine           \(docker.engineLabel ?? "unknown")")
            } else {
                lines.append("  socket           none (no engine socket found)")
            }
            if let error = docker.error {
                lines.append("  error            \(error)")
            }
            if !docker.containers.isEmpty {
                lines.append("  containers       \(docker.containers.count) running")
                for container in docker.containers {
                    let project = container.composeProject.map { "[\($0)] " } ?? ""
                    lines.append("    \(project)\(container.name)  (\(container.image))")
                    if let stats = container.stats {
                        lines.append(
                            String(
                                format: "      cpu %.1f%% · mem %.1f MB / %.1f GB · net rx %.2f MB tx %.2f MB · block r %.2f MB w %.2f MB · pids %d",
                                stats.cpuPercent,
                                Double(stats.memoryBytes) / 1_048_576.0,
                                Double(stats.memoryLimitBytes) / 1_000_000_000.0,
                                Double(stats.networkRxBytes) / 1_048_576.0,
                                Double(stats.networkTxBytes) / 1_048_576.0,
                                Double(stats.blockReadBytes) / 1_048_576.0,
                                Double(stats.blockWriteBytes) / 1_048_576.0,
                                stats.pids
                            )
                        )
                    } else {
                        lines.append("      (no stats sample yet)")
                    }
                }
            }
        }

        if !notes.isEmpty {
            lines.append("")
            lines.append("Notes")
            for note in notes {
                lines.append("  - \(note)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func bytesToGiB(_ bytes: UInt64) -> Double {
        Double(bytes) / 1_073_741_824.0
    }
}
