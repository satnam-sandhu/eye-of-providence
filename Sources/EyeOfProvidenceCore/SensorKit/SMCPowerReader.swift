import CPrivateSensors
import Foundation

/// Whole-Mac power draw from AppleSMC (`PSTR`, falling back to `PDTR`/`PD0R`).
/// macOS 27 blocks the public IOReport per-rail energy counters without a
/// private entitlement, so per-rail CPU/GPU/ANE watts are not available; the
/// SMC system total is readable without root on Apple Silicon laptops.
final class SMCPowerReader {
    private let smc: OpaquePointer

    init?() {
        guard let opened = eop_smc_open() else { return nil }
        smc = opened
    }

    deinit {
        eop_smc_close(smc)
    }

    func readSystemWatts() -> Double? {
        for key in ["PSTR", "PDTR", "PD0R"] {
            guard let code = SMCCodec.fourCC(key) else { continue }
            var type: UInt32 = 0
            var size: UInt32 = 0
            guard eop_smc_key_info(smc, code, &type, &size) == 0, size >= 4, size <= 32 else { continue }
            var bytes = [UInt8](repeating: 0, count: 32)
            guard eop_smc_read_key(smc, code, size, &bytes, nil) == 0 else { continue }
            if let value = SMCCodec.decodeFloat(bytes, type: type), value.isFinite, value > 0.1, value < 500 {
                return value
            }
        }
        return nil
    }
}
