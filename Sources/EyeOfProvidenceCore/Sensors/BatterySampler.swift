import Foundation
import IOKit
import IOKit.ps

public struct BatterySample: Sendable, Codable, Equatable {
    public let isPresent: Bool
    public let percent: Double?
    public let isCharging: Bool
    public let isOnAC: Bool?
    public let timeRemainingMinutes: Int?
    /// Power flowing into the battery while charging (voltage × amperage).
    public let chargingWatts: Double?
    public let adapterWatts: Double?
    /// Whole-Mac power draw from SMC `PSTR`, when readable.
    public let systemPowerWatts: Double?

    public init(
        isPresent: Bool,
        percent: Double?,
        isCharging: Bool,
        isOnAC: Bool?,
        timeRemainingMinutes: Int?,
        chargingWatts: Double?,
        adapterWatts: Double?,
        systemPowerWatts: Double? = nil
    ) {
        self.isPresent = isPresent
        self.percent = percent
        self.isCharging = isCharging
        self.isOnAC = isOnAC
        self.timeRemainingMinutes = timeRemainingMinutes
        self.chargingWatts = chargingWatts
        self.adapterWatts = adapterWatts
        self.systemPowerWatts = systemPowerWatts
    }

    public func withSystemPower(_ watts: Double?) -> BatterySample {
        BatterySample(
            isPresent: isPresent,
            percent: percent,
            isCharging: isCharging,
            isOnAC: isOnAC,
            timeRemainingMinutes: timeRemainingMinutes,
            chargingWatts: chargingWatts,
            adapterWatts: adapterWatts,
            systemPowerWatts: watts
        )
    }

    /// Desktops (Mac mini/Studio, some MacBook configurations) report no battery.
    public static let absent = BatterySample(
        isPresent: false,
        percent: nil,
        isCharging: false,
        isOnAC: nil,
        timeRemainingMinutes: nil,
        chargingWatts: nil,
        adapterWatts: nil
    )
}

public final class BatterySampler {
    private var cachedRegistry: SmartBattery?
    private var cachedRegistryAt: TimeInterval = -.infinity
    /// The IORegistry read costs ~1.5 ms; charging watts change slowly, so it
    /// is refreshed every 10 s instead of on every tick.
    private let registryRefreshInterval: TimeInterval = 10.0

    public init() {}

    public func sample() -> BatterySample {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return .absent
        }

        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue()
                as? [String: Any]
            else { continue }
            guard (description[kIOPSIsPresentKey] as? Bool) == true else { continue }
            if let type = description[kIOPSTypeKey] as? String, type != kIOPSInternalBatteryType {
                continue
            }
            guard let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maxCapacity = description[kIOPSMaxCapacityKey] as? Int,
                  maxCapacity > 0
            else { continue }

            let percent = min(max(Double(current) / Double(maxCapacity) * 100.0, 0), 100)
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false
            let onAC = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue

            var minutes: Int?
            let timeKey = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
            if let raw = description[timeKey] as? Int, raw > 0, raw <= 60 * 24 * 3 {
                minutes = raw
            }

            let now = ProcessInfo.processInfo.systemUptime
            if cachedRegistry == nil || now - cachedRegistryAt >= registryRefreshInterval {
                cachedRegistry = Self.readSmartBattery()
                cachedRegistryAt = now
            }
            let registry = cachedRegistry ?? SmartBattery()
            var chargingWatts: Double?
            if charging, let voltage = registry.voltageMillivolts, let amperage = registry.amperageMilliamps,
               voltage > 0, amperage > 0 {
                chargingWatts = Double(voltage) * Double(amperage) / 1_000_000.0
            }

            return BatterySample(
                isPresent: true,
                percent: percent,
                isCharging: charging,
                isOnAC: onAC,
                timeRemainingMinutes: minutes,
                chargingWatts: chargingWatts,
                adapterWatts: registry.adapterWatts
            )
        }
        return .absent
    }

    private struct SmartBattery {
        var voltageMillivolts: Int?
        var amperageMilliamps: Int?
        var adapterWatts: Double?
    }

    private static func readSmartBattery() -> SmartBattery {
        var result = SmartBattery()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return result }
        defer { IOObjectRelease(service) }

        var propertiesRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propertiesRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = propertiesRef?.takeRetainedValue() as? [String: Any]
        else {
            return result
        }

        result.voltageMillivolts = properties["Voltage"] as? Int
        result.amperageMilliamps = (properties["Amperage"] as? Int) ?? (properties["InstantAmperage"] as? Int)
        if let adapter = properties["AdapterDetails"] as? [String: Any] {
            if let watts = adapter["Watts"] as? Int {
                result.adapterWatts = Double(watts)
            } else if let watts = adapter["Watts"] as? Double {
                result.adapterWatts = watts
            }
        }
        return result
    }
}
