import Foundation

/// Ordered temperature providers: curated SMC keys first, HID services
/// second, and — when neither answers — no numeric temperature at all
/// (`thermalState` still works). Every provider degrades to nil.
public final class TemperatureProviderChain {
    private let smc: SMCTemperatureProvider?
    private let hid: HIDTemperatureProvider?

    /// Which providers initialized successfully on this machine.
    public let availableSources: [String]
    /// Number of SMC keys enumerated (diagnostics).
    public let smcKeyCount: Int

    public init() {
        let smc = SMCTemperatureProvider()
        let hid = HIDTemperatureProvider()
        self.smc = smc
        self.hid = hid
        var sources: [String] = []
        if smc != nil { sources.append("SMC") }
        if hid != nil { sources.append("HID") }
        self.availableSources = sources
        self.smcKeyCount = smc?.totalKeyCount ?? 0
    }

    /// First provider that returns a plausible CPU die reading wins.
    /// `includeGPU: false` skips GPU sensor reads (cheaper alternate ticks).
    public func read(includeGPU: Bool = true) -> TemperatureReading? {
        if let reading = smc?.read(includeGPU: includeGPU) { return reading }
        if let reading = hid?.read() { return reading }
        return nil
    }
}
