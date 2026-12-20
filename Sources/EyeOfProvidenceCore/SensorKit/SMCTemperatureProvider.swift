import CPrivateSensors
import Foundation

/// Reads CPU/GPU die temperatures from AppleSMC `flt ` keys.
///
/// The sensor catalog is discovered once: every SMC key is listed, `T*` keys
/// with type `flt ` are classified into CPU/GPU families, and only plausible
/// die sensors are kept. This adapts to any M-series chip without hardcoding
/// per-generation key lists (though the family prefixes come from the
/// community tables noted in THIRD_PARTY_NOTICES.md).
final class SMCTemperatureProvider {
    struct CatalogEntry: Sendable {
        let key: UInt32
        let keyString: String
        let category: SensorCategory
        let size: UInt32
    }

    private let smc: OpaquePointer
    private let catalog: [CatalogEntry]
    let totalKeyCount: Int

    init?() {
        guard let opened = eop_smc_open() else { return nil }

        let keyCount = Int(eop_smc_key_count(opened))
        guard keyCount > 0 else {
            eop_smc_close(opened)
            return nil
        }

        var entries: [CatalogEntry] = []
        entries.reserveCapacity(48)

        for index in 0..<keyCount {
            var key: UInt32 = 0
            guard eop_smc_key_at(opened, Int32(index), &key) == 0 else { continue }
            let keyString = SMCCodec.string(fromFourCC: key)
            guard keyString.hasPrefix("T") else { continue }

            // CPU and GPU die sensors are catalogued; `read(includeGPU:)` lets
            // the engine sample GPU keys on every other temperature tick to
            // keep SMC read cost down.
            let category = SMCCodec.classify(key: keyString)
            guard category != .other else { continue }

            var type: UInt32 = 0
            var size: UInt32 = 0
            guard eop_smc_key_info(opened, key, &type, &size) == 0 else { continue }
            guard SMCCodec.string(fromFourCC: type).hasPrefix("flt"), size >= 4, size <= 32 else { continue }

            entries.append(CatalogEntry(key: key, keyString: keyString, category: category, size: size))
        }

        let hasCPUSensor = entries.contains { $0.category.isCPU }
        guard hasCPUSensor else {
            eop_smc_close(opened)
            return nil
        }

        self.smc = opened
        self.catalog = entries
        self.totalKeyCount = keyCount
    }

    deinit {
        eop_smc_close(smc)
    }

    func read(includeGPU: Bool = true) -> TemperatureReading? {
        var cpuValues: [Double] = []
        var gpuValues: [Double] = []
        var readings: [SensorReading] = []

        for entry in catalog {
            if entry.category == .gpu, !includeGPU { continue }
            var bytes = [UInt8](repeating: 0, count: 32)
            guard eop_smc_read_key(smc, entry.key, entry.size, &bytes, nil) == 0 else { continue }
            guard let celsius = SMCCodec.decodeFloat(bytes, type: SMCCodec.fourCC("flt ") ?? 0),
                  SMCCodec.isPlausibleTemperature(celsius)
            else { continue }

            readings.append(SensorReading(name: entry.keyString, category: entry.category, celsius: celsius))
            if entry.category.isCPU {
                cpuValues.append(celsius)
            } else if entry.category == .gpu {
                gpuValues.append(celsius)
            }
        }

        guard let hottest = cpuValues.max() else { return nil }
        let average = cpuValues.reduce(0, +) / Double(cpuValues.count)

        return TemperatureReading(
            source: "SMC",
            hottestDieC: hottest,
            averageCPUDieC: average,
            gpuHottestC: gpuValues.max(),
            sensors: readings
        )
    }
}
