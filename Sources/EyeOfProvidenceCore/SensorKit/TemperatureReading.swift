import CPrivateSensors
import Foundation

/// Raw reading from one temperature sensor.
public struct SensorReading: Sendable, Codable, Equatable {
    public let name: String
    public let category: SensorCategory
    public let celsius: Double

    public init(name: String, category: SensorCategory, celsius: Double) {
        self.name = name
        self.category = category
        self.celsius = celsius
    }
}

public enum SensorCategory: String, Sendable, Codable {
    case cpuPerformance
    case cpuEfficiency
    /// M3-family CPU die sensors live under Tf0*/Tf4*.
    case cpuOther
    case gpu
    case other

    public var isCPU: Bool {
        switch self {
        case .cpuPerformance, .cpuEfficiency, .cpuOther: return true
        case .gpu, .other: return false
        }
    }
}

/// Aggregated temperature picture for the thermal tile.
public struct TemperatureReading: Sendable, Codable, Equatable {
    /// "SMC" or "HID".
    public let source: String
    public let hottestDieC: Double?
    public let averageCPUDieC: Double?
    public let gpuHottestC: Double?
    public let sensors: [SensorReading]

    public init(
        source: String,
        hottestDieC: Double?,
        averageCPUDieC: Double?,
        gpuHottestC: Double?,
        sensors: [SensorReading]
    ) {
        self.source = source
        self.hottestDieC = hottestDieC
        self.averageCPUDieC = averageCPUDieC
        self.gpuHottestC = gpuHottestC
        self.sensors = sensors
    }

    /// The headline "CPU die" temperature: mean of the hotter half of the CPU
    /// die sensors. A single hotspot diode runs a few degrees hotter than the
    /// rest, so the raw maximum is kept as detail rather than the headline.
    /// Falls back to `hottestDieC` when per-sensor readings are unavailable
    /// (e.g. sampled fixtures).
    public var typicalDieC: Double? {
        let values = sensors
            .filter { $0.category.isCPU }
            .map(\.celsius)
            .sorted(by: >)
        guard !values.isEmpty else { return hottestDieC }
        let hotterHalf = values.prefix((values.count + 1) / 2)
        return hotterHalf.reduce(0, +) / Double(hotterHalf.count)
    }

    /// Typical GPU die temperature: mean of the hotter half of the GPU die
    /// sensors (`Tg*` / `Tf1*` / `Tf2*`), falling back to `gpuHottestC`.
    public var typicalGPUDieC: Double? {
        let values = sensors
            .filter { $0.category == .gpu }
            .map(\.celsius)
            .sorted(by: >)
        guard !values.isEmpty else { return gpuHottestC }
        let hotterHalf = values.prefix((values.count + 1) / 2)
        return hotterHalf.reduce(0, +) / Double(hotterHalf.count)
    }
}

/// Thin Swift wrapper over the C private-sensor shim.
public enum PrivateSensors {
    public static var capabilities: UInt32 {
        eop_private_sensor_capabilities()
    }

    /// Reads all HID temperature services. Returns nil when the private
    /// symbols are unavailable (negative C return), otherwise the raw list.
    static func readHIDTemperatures() -> [(name: String, celsius: Double)]? {
        let capacity = 128
        var buffer = [eop_hid_temp_t](repeating: eop_hid_temp_t(), count: capacity)
        let count = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
            eop_hid_read_temperatures(pointer.baseAddress, Int32(capacity))
        }
        guard count >= 0 else { return nil }
        return (0..<Int(count)).map { index in
            var entry = buffer[index]
            let name = withUnsafePointer(to: &entry.name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: 64) { cString in
                    String(cString: cString)
                }
            }
            return (name, entry.celsius)
        }
    }
}
