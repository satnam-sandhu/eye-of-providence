import EyeOfProvidenceCore
import Foundation

enum Fixtures {
    static let gib: UInt64 = 1_073_741_824

    static func cpu(total: Double = 10, heat: Double = 10) -> CPUSample {
        CPUSample(
            totalPercent: total,
            perCorePercent: [heat, heat],
            tiers: [TierUsage(index: 0, name: "Super", logicalCores: 2, usagePercent: heat)],
            heatTierPercent: heat,
            loadAverage: .zero
        )
    }

    static func memory(pressure: MemoryPressureLevel = .normal, swapUsedGiB: Double = 0) -> MemorySample {
        let raw: Int
        switch pressure {
        case .normal: raw = 1
        case .warning: raw = 2
        case .critical: raw = 4
        }
        return MemorySample(
            totalBytes: 16 * gib,
            usedBytes: 8 * gib,
            appBytes: 4 * gib,
            wiredBytes: 2 * gib,
            compressedBytes: 2 * gib,
            cachedBytes: 1 * gib,
            freeBytes: 1 * gib,
            swapUsedBytes: UInt64(swapUsedGiB * Double(gib)),
            swapTotalBytes: 4 * gib,
            pressure: pressure,
            pressureRawValue: raw
        )
    }

    static func thermal(state: ThermalStateLevel = .nominal, die: Double? = nil) -> ThermalSample {
        let temperature = die.map {
            TemperatureReading(
                source: "SMC",
                hottestDieC: $0,
                averageCPUDieC: $0 - 2,
                gpuHottestC: nil,
                sensors: []
            )
        }
        return ThermalSample(state: state, pressureLevel: 0, temperature: temperature)
    }

    static func disk(
        available: UInt64 = 250_000_000_000,
        total: UInt64 = 500_000_000_000,
        docker: UInt64? = nil
    ) -> DiskSample {
        DiskSample(
            mountPath: "/",
            totalBytes: total,
            availableBytes: available,
            strictFreeBytes: available,
            dockerImageBytes: docker
        )
    }

    static func battery(present: Bool = true, charging: Bool = false) -> BatterySample {
        BatterySample(
            isPresent: present,
            percent: present ? 80 : nil,
            isCharging: present && charging,
            isOnAC: present ? charging : nil,
            timeRemainingMinutes: nil,
            chargingWatts: charging ? 20 : nil,
            adapterWatts: present ? 30 : nil
        )
    }

    static func snapshot(
        cpu: CPUSample? = Fixtures.cpu(),
        memory: MemorySample = Fixtures.memory(),
        thermal: ThermalSample = Fixtures.thermal(),
        disk: DiskSample = Fixtures.disk(),
        battery: BatterySample = Fixtures.battery(),
        processes: [ProcessSample] = [],
        uptime: TimeInterval = 100
    ) -> MetricsSnapshot {
        MetricsSnapshot(
            timestamp: Date(timeIntervalSince1970: uptime),
            uptime: uptime,
            cpu: cpu,
            memory: memory,
            thermal: thermal,
            disk: disk,
            battery: battery,
            processes: processes,
            selfUsage: nil
        )
    }

    static func statuses(
        cpu: StatusLevel = .normal,
        memory: StatusLevel = .normal,
        thermal: StatusLevel = .normal,
        disk: StatusLevel = .normal
    ) -> StatusSet {
        StatusSet(
            cpu: TileStatus(level: cpu, word: "CPU"),
            memory: TileStatus(level: memory, word: "Memory"),
            thermal: TileStatus(level: thermal, word: "Thermal"),
            disk: TileStatus(level: disk, word: "Disk")
        )
    }

    static func culprit(
        id: String = "docker",
        name: String = "Docker Desktop VM",
        cpu: Double = 280,
        memoryGiB: Double = 6.4
    ) -> RankedCulprit {
        RankedCulprit(
            id: id,
            name: name,
            cpuPercent: cpu,
            memoryBytes: UInt64(memoryGiB * Double(gib)),
            processCount: 1
        )
    }
}
