import CPrivateSensors
import Foundation

public enum ThermalStateLevel: String, Sendable, Codable, Equatable {
    case nominal
    case fair
    case serious
    case critical

    public var displayName: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }
}

public struct ThermalSample: Sendable, Codable, Equatable {
    public let state: ThermalStateLevel
    /// Raw 5-level thermal pressure from `com.apple.system.thermalpressurelevel`, when readable.
    public let pressureLevel: Int?
    public let temperature: TemperatureReading?

    public init(state: ThermalStateLevel, pressureLevel: Int?, temperature: TemperatureReading?) {
        self.state = state
        self.pressureLevel = pressureLevel
        self.temperature = temperature
    }
}

/// Reads OS thermal state (always available) and the optional 5-level thermal
/// pressure notification state. Numeric die temperatures come from the
/// injected `TemperatureProviderChain`.
public final class ThermalSampler {
    public init() {}

    public func sample(temperature: TemperatureReading?) -> ThermalSample {
        let state = ThermalStateLevel(ProcessInfo.processInfo.thermalState)
        let raw = eop_thermal_pressure_read()
        return ThermalSample(
            state: state,
            pressureLevel: raw >= 0 ? Int(raw) : nil,
            temperature: temperature
        )
    }
}
