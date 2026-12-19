import Foundation

/// Fallback temperature provider using IOHIDEventSystemClient temperature
/// services (PMU tdie / pACC / eACC die diodes, or whatever the chip exposes).
final class HIDTemperatureProvider {
    init?() {
        guard let raw = PrivateSensors.readHIDTemperatures(), !raw.isEmpty else { return nil }
        let hasCPU = raw.contains { SMCCodec.classifyHID(name: $0.name).isCPU }
        guard hasCPU else { return nil }
    }

    func read() -> TemperatureReading? {
        guard let raw = PrivateSensors.readHIDTemperatures(), !raw.isEmpty else { return nil }

        var cpuValues: [Double] = []
        var readings: [SensorReading] = []

        for item in raw {
            guard SMCCodec.isPlausibleTemperature(item.celsius) else { continue }
            let category = SMCCodec.classifyHID(name: item.name)
            guard category.isCPU else { continue }
            readings.append(SensorReading(name: item.name, category: category, celsius: item.celsius))
            cpuValues.append(item.celsius)
        }

        guard let hottest = cpuValues.max() else { return nil }
        let average = cpuValues.reduce(0, +) / Double(cpuValues.count)

        return TemperatureReading(
            source: "HID",
            hottestDieC: hottest,
            averageCPUDieC: average,
            gpuHottestC: nil,
            sensors: readings
        )
    }
}
