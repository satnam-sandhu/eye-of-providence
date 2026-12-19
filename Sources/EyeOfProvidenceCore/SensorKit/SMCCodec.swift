import Foundation

/// Pure encoding/decoding helpers for SMC data. Kept free of IOKit so they can
/// be unit-tested with fixtures.
public enum SMCCodec {
    /// Packs a 4-character SMC key/type into its big-endian numeric FourCC
    /// (e.g. "Tp01" → 0x54703031), which is what the kernel expects.
    public static func fourCC(_ string: String) -> UInt32? {
        let bytes = Array(string.utf8)
        guard bytes.count == 4 else { return nil }
        return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
    }

    /// Inverse of `fourCC`.
    public static func string(fromFourCC value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Decodes a `flt ` (IEEE-754 little-endian float) SMC value.
    public static func decodeFloat(_ bytes: [UInt8], type: UInt32) -> Double? {
        guard string(fromFourCC: type).hasPrefix("flt"), bytes.count >= 4 else { return nil }
        let bits = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        let value = Double(Float(bitPattern: bits))
        return value.isFinite ? value : nil
    }

    /// Plausible die-temperature window; rejects garbage readings.
    public static func isPlausibleTemperature(_ celsius: Double) -> Bool {
        celsius.isFinite && celsius >= 5.0 && celsius <= 125.0
    }

    /// Classifies an SMC `T*` key into a sensor family.
    ///
    /// Apple Silicon layouts (from MIT-licensed community tables):
    /// - M1/M2: Tp* = P-core die, Te* = E-core die, Tg* = GPU
    /// - M3:    Te*, Tf0*/Tf4* = CPU, Tf1*/Tf2* = GPU
    /// - M4/M5: Tp*, Te* = CPU, Tg* = GPU
    /// Everything else (TH* storage, TB* battery, Ts* palm rest) is ignored
    /// for headline temperatures.
    public static func classify(key: String) -> SensorCategory {
        if key.hasPrefix("Tp") { return .cpuPerformance }
        if key.hasPrefix("Te") { return .cpuEfficiency }
        if key.hasPrefix("Tf0") || key.hasPrefix("Tf4") { return .cpuOther }
        if key.hasPrefix("Tg") || key.hasPrefix("Tf1") || key.hasPrefix("Tf2") { return .gpu }
        return .other
    }

    /// Classifies an IOHID temperature service product name.
    public static func classifyHID(name: String) -> SensorCategory {
        let lower = name.lowercased()
        if lower.contains("tdie") || lower.hasPrefix("pacc") || lower.hasPrefix("eacc") || lower.contains("cpu") {
            return .cpuOther
        }
        if lower.contains("gpu") {
            return .gpu
        }
        return .other
    }
}
