import CPrivateSensors
import Foundation

/// Reads fan count (`FNum`) and fan RPMs (`F0Ac`, `F1Ac`, …) from AppleSMC.
/// Fanless Macs (MacBook Air) report 0 fans; a missing key is treated as
/// fanless so thresholds stay on the conservative laptop profile.
final class SMCFanReader {
    private let smc: OpaquePointer
    let fanCount: Int

    init?() {
        guard let opened = eop_smc_open() else { return nil }
        guard let count = Self.readNumber(opened, key: "FNum") else {
            eop_smc_close(opened)
            return nil
        }
        smc = opened
        fanCount = max(0, Int(count.rounded()))
    }

    deinit {
        eop_smc_close(smc)
    }

    /// Current RPM per fan; empty on fanless Macs or when keys are unreadable.
    func readRPMs() -> [Int] {
        guard fanCount > 0 else { return [] }
        return (0..<fanCount).compactMap { index in
            Self.readNumber(smc, key: "F\(index)Ac").map { Int($0.rounded()) }
        }
    }

    private static func readNumber(_ smc: OpaquePointer, key: String) -> Double? {
        guard let keyCode = SMCCodec.fourCC(key) else { return nil }
        var type: UInt32 = 0
        var size: UInt32 = 0
        guard eop_smc_key_info(smc, keyCode, &type, &size) == 0, size > 0, size <= 32 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard eop_smc_read_key(smc, keyCode, size, &bytes, nil) == 0 else { return nil }

        let typeString = SMCCodec.string(fromFourCC: type).trimmingCharacters(in: .whitespaces)
        switch typeString {
        case "flt":
            return SMCCodec.decodeFloat(bytes, type: type)
        case "fpe2": // fixed point 14.2, big-endian
            let raw = Int(bytes[0]) << 8 | Int(bytes[1])
            return Double(raw) / 4.0
        case "ui8":
            return Double(bytes[0])
        case "ui16":
            return Double(Int(bytes[0]) << 8 | Int(bytes[1]))
        default:
            return nil
        }
    }
}
