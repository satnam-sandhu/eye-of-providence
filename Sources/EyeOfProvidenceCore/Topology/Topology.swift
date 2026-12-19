import Foundation

/// Reads the machine's chip topology without hardcoding any cluster names or
/// core counts. Works across M1–M5+ and future Apple Silicon.
public enum Topology {
    /// Snapshot of the current machine using real sysctls.
    public static func current() -> ChipInfo {
        var values = SysctlValues()
        let stringKeys = ["hw.model", "machdep.cpu.brand_string"]
        for key in stringKeys {
            if let value = Sysctl.string(key) {
                values.strings[key] = value
            }
        }
        for key in ["hw.logicalcpu", "hw.physicalcpu", "hw.nperflevels"] {
            if let value = Sysctl.int(key) {
                values.ints[key] = value
            }
        }
        if let memory = Sysctl.uint64("hw.memsize") {
            values.uint64s["hw.memsize"] = memory
        }

        let levelCount = max(0, min(values.ints["hw.nperflevels"] ?? 0, 8))
        for index in 0..<levelCount {
            if let name = Sysctl.string("hw.perflevel\(index).name") {
                values.strings["hw.perflevel\(index).name"] = name
            }
            for metric in ["physicalcpu", "logicalcpu"] {
                if let value = Sysctl.int("hw.perflevel\(index).\(metric)") {
                    values.ints["hw.perflevel\(index).\(metric)"] = value
                }
            }
        }

        return parse(values, osVersion: OperatingSystemVersionString.current())
    }

    /// Pure parser so topology logic can be tested against fixtures from any
    /// Apple Silicon generation.
    public static func parse(_ values: SysctlValues, osVersion: String) -> ChipInfo {
        let model = values.strings["hw.model"] ?? "unknown"
        let brand = values.strings["machdep.cpu.brand_string"] ?? "Apple Silicon"
        let logical = values.ints["hw.logicalcpu"] ?? 0
        let physical = values.ints["hw.physicalcpu"] ?? logical
        let memory = values.uint64s["hw.memsize"] ?? 0

        let declaredLevels = values.ints["hw.nperflevels"] ?? 0
        var levels: [PerformanceLevel] = []
        if declaredLevels > 0 {
            for index in 0..<min(declaredLevels, 8) {
                let prefix = "hw.perflevel\(index)"
                let tierLogical = values.ints["\(prefix).logicalcpu"] ?? 0
                let tierPhysical = values.ints["\(prefix).physicalcpu"] ?? tierLogical
                guard tierLogical > 0 || tierPhysical > 0 else { continue }
                let name = values.strings["\(prefix).name"] ?? "Tier \(index)"
                levels.append(
                    PerformanceLevel(
                        index: index,
                        name: name,
                        physicalCores: tierPhysical,
                        logicalCores: tierLogical
                    )
                )
            }
        }
        if levels.isEmpty && logical > 0 {
            // Kernels without hw.perflevel* still get a single generic tier.
            levels = [
                PerformanceLevel(
                    index: 0,
                    name: "CPU",
                    physicalCores: physical,
                    logicalCores: logical
                ),
            ]
        }

        return ChipInfo(
            modelIdentifier: model,
            brandString: brand,
            osVersion: osVersion,
            logicalCores: logical,
            physicalCores: physical,
            memoryBytes: memory,
            performanceLevels: levels
        )
    }
}

enum OperatingSystemVersionString {
    static func current() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}
