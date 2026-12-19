import EyeOfProvidenceCore
import Testing

@Suite("Topology")
struct TopologyTests {
    private func m5AirValues() -> SysctlValues {
        SysctlValues(
            strings: [
                "hw.model": "Mac17,3",
                "machdep.cpu.brand_string": "Apple M5",
                "hw.perflevel0.name": "Super",
                "hw.perflevel1.name": "Efficiency",
            ],
            ints: [
                "hw.logicalcpu": 10,
                "hw.physicalcpu": 10,
                "hw.nperflevels": 2,
                "hw.perflevel0.physicalcpu": 4,
                "hw.perflevel0.logicalcpu": 4,
                "hw.perflevel1.physicalcpu": 6,
                "hw.perflevel1.logicalcpu": 6,
            ],
            uint64s: [
                "hw.memsize": 17_179_869_184,
            ]
        )
    }

    @Test("M5 Air reports Super/Efficiency tiers and uses tier 0 as heat tier")
    func m5Air() {
        let info = Topology.parse(m5AirValues(), osVersion: "27.2.1")

        #expect(info.modelIdentifier == "Mac17,3")
        #expect(info.brandString == "Apple M5")
        #expect(info.osVersion == "27.2.1")
        #expect(info.logicalCores == 10)
        #expect(info.memoryGiB == 16.0)
        #expect(info.performanceLevels.count == 2)

        let heat = info.heatTier
        #expect(heat?.name == "Super")
        #expect(heat?.logicalCores == 4)
        #expect(heat?.physicalCores == 4)
        #expect(info.heatTierCapacityPercent == 400.0)

        let efficiency = info.performanceLevels[1]
        #expect(efficiency.name == "Efficiency")
        #expect(efficiency.logicalCores == 6)
    }

    @Test("M1 layout (Performance/Efficiency) parses without hardcoded names")
    func m1() {
        let values = SysctlValues(
            strings: [
                "hw.model": "MacBookAir10,1",
                "machdep.cpu.brand_string": "Apple M1",
                "hw.perflevel0.name": "Performance",
                "hw.perflevel1.name": "Efficiency",
            ],
            ints: [
                "hw.logicalcpu": 8,
                "hw.physicalcpu": 8,
                "hw.nperflevels": 2,
                "hw.perflevel0.physicalcpu": 4,
                "hw.perflevel0.logicalcpu": 4,
                "hw.perflevel1.physicalcpu": 4,
                "hw.perflevel1.logicalcpu": 4,
            ],
            uint64s: ["hw.memsize": 8_589_934_592]
        )

        let info = Topology.parse(values, osVersion: "15.0")
        #expect(info.brandString == "Apple M1")
        #expect(info.heatTier?.name == "Performance")
        #expect(info.performanceLevels.map(\.logicalCores) == [4, 4])
        #expect(info.memoryGiB == 8.0)
    }

    @Test("M1 Max with performance levels of unequal core counts")
    func m1Max() {
        let values = SysctlValues(
            strings: [
                "hw.model": "MacBookPro18,2",
                "machdep.cpu.brand_string": "Apple M1 Max",
                "hw.perflevel0.name": "Performance",
                "hw.perflevel1.name": "Efficiency",
            ],
            ints: [
                "hw.logicalcpu": 10,
                "hw.physicalcpu": 10,
                "hw.nperflevels": 2,
                "hw.perflevel0.physicalcpu": 8,
                "hw.perflevel0.logicalcpu": 8,
                "hw.perflevel1.physicalcpu": 2,
                "hw.perflevel1.logicalcpu": 2,
            ],
            uint64s: ["hw.memsize": 68_719_476_736]
        )

        let info = Topology.parse(values, osVersion: "14.6")
        #expect(info.heatTierCapacityPercent == 800.0)
        #expect(info.performanceLevels[1].logicalCores == 2)
    }

    @Test("Kernels without hw.perflevel* fall back to a single generic tier")
    func singleTierFallback() {
        let values = SysctlValues(
            strings: ["hw.model": "Mac99,1", "machdep.cpu.brand_string": "Apple M9"],
            ints: ["hw.logicalcpu": 12, "hw.physicalcpu": 12],
            uint64s: ["hw.memsize": 32 * 1_073_741_824]
        )

        let info = Topology.parse(values, osVersion: "30.0")
        #expect(info.performanceLevels.count == 1)
        #expect(info.heatTier?.name == "CPU")
        #expect(info.heatTier?.logicalCores == 12)
        #expect(info.heatTierCapacityPercent == 1200.0)
    }

    @Test("Missing perflevel fields are skipped instead of producing zero-core tiers")
    func skipsEmptyTiers() {
        let values = SysctlValues(
            strings: ["hw.perflevel0.name": "Performance"],
            ints: [
                "hw.logicalcpu": 8,
                "hw.nperflevels": 3,
                "hw.perflevel0.logicalcpu": 4,
                "hw.perflevel1.logicalcpu": 0,
                "hw.perflevel2.logicalcpu": 4,
            ]
        )

        let info = Topology.parse(values, osVersion: "14.0")
        #expect(info.performanceLevels.count == 2)
        #expect(info.performanceLevels.map(\.index) == [0, 2])
        #expect(info.heatTier?.name == "Performance")
    }

    @Test("Current machine topology is internally consistent")
    func currentMachine() {
        let info = Topology.current()
        #expect(!info.modelIdentifier.isEmpty)
        #expect(info.logicalCores > 0)
        #expect(info.memoryBytes > 0)
        #expect(!info.performanceLevels.isEmpty)
        if info.performanceLevels.count > 1 {
            let logicalSum = info.performanceLevels.reduce(0) { $0 + $1.logicalCores }
            #expect(logicalSum == info.logicalCores)
        }
        #expect(info.heatTierCapacityPercent > 0)
    }
}
