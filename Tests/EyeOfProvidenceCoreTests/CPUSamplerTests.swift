import EyeOfProvidenceCore
import Testing

@Suite("CPUSampler")
struct CPUSamplerTests {
    private func topology(_ levels: [(name: String, logical: Int, physical: Int)]) -> ChipInfo {
        ChipInfo(
            modelIdentifier: "Test1,1",
            brandString: "Apple Test",
            osVersion: "14.0",
            logicalCores: levels.reduce(0) { $0 + $1.logical },
            physicalCores: levels.reduce(0) { $0 + $1.physical },
            memoryBytes: 16 * 1_073_741_824,
            performanceLevels: levels.enumerated().map { index, level in
                PerformanceLevel(index: index, name: level.name, physicalCores: level.physical, logicalCores: level.logical)
            }
        )
    }

    @Test("Per-core, total and tier percentages from tick deltas")
    func deltas() {
        let chip = topology([("Super", 4, 4), ("Efficiency", 6, 6)])
        // 10 cores: first 4 are heat tier, last 6 efficiency.
        let previous = Array(repeating: CPUTicks(user: 0, system: 0, idle: 0, nice: 0), count: 10)
        var current = Array(repeating: CPUTicks(user: 0, system: 0, idle: 100, nice: 0), count: 10) // idle cores
        current[0] = CPUTicks(user: 80, system: 10, idle: 10, nice: 0)   // 90%
        current[1] = CPUTicks(user: 50, system: 0, idle: 50, nice: 0)    // 50%
        current[2] = CPUTicks(user: 100, system: 0, idle: 0, nice: 0)    // 100%
        current[3] = CPUTicks(user: 0, system: 20, idle: 80, nice: 0)    // 20%
        current[4] = CPUTicks(user: 10, system: 0, idle: 90, nice: 0)    // 10%
        // cores 5..9 idle (0%)

        let sample = CPUSampler.compute(previous: previous, current: current, topology: chip)

        #expect(sample.perCorePercent.count == 10)
        #expect(abs(sample.perCorePercent[0] - 90) < 0.001)
        #expect(abs(sample.perCorePercent[1] - 50) < 0.001)
        #expect(abs(sample.perCorePercent[2] - 100) < 0.001)
        #expect(abs(sample.perCorePercent[3] - 20) < 0.001)
        #expect(abs(sample.perCorePercent[4] - 10) < 0.001)
        #expect(sample.perCorePercent[5] == 0)

        // Total busy ticks = 90+50+100+20+10 = 270 of 1000 => 27%.
        #expect(abs(sample.totalPercent - 27) < 0.001)

        #expect(sample.tiers.count == 2)
        #expect(sample.tiers[0].name == "Super")
        #expect(sample.tiers[0].logicalCores == 4)
        #expect(abs(sample.tiers[0].usagePercent - 65) < 0.001) // (90+50+100+20)/4
        #expect(sample.tiers[1].name == "Efficiency")
        #expect(sample.tiers[1].logicalCores == 6)
        #expect(abs(sample.tiers[1].usagePercent - (10.0 / 6.0)) < 0.001)
        #expect(abs(sample.heatTierPercent - 65) < 0.001)
    }

    @Test("Tier boundaries follow the topology's core counts (8+2 M1 Max layout)")
    func unequalTiers() {
        let chip = topology([("Performance", 8, 8), ("Efficiency", 2, 2)])
        let previous = Array(repeating: CPUTicks(user: 0, system: 0, idle: 0, nice: 0), count: 10)
        var current = Array(repeating: CPUTicks(user: 0, system: 0, idle: 100, nice: 0), count: 10)
        for index in 0..<8 {
            current[index] = CPUTicks(user: 100, system: 0, idle: 0, nice: 0) // all performance cores busy
        }
        let sample = CPUSampler.compute(previous: previous, current: current, topology: chip)
        #expect(abs(sample.heatTierPercent - 100) < 0.001)
        #expect(abs(sample.tiers[1].usagePercent - 0) < 0.001)
        #expect(abs(sample.totalPercent - 80) < 0.001)
    }

    @Test("Nice time counts as CPU usage")
    func niceTime() {
        let chip = topology([("CPU", 1, 1)])
        let sample = CPUSampler.compute(
            previous: [CPUTicks(user: 0, system: 0, idle: 0, nice: 0)],
            current: [CPUTicks(user: 10, system: 10, idle: 60, nice: 20)],
            topology: chip
        )
        #expect(abs(sample.totalPercent - 40) < 0.001)
        #expect(abs(sample.perCorePercent[0] - 40) < 0.001)
    }

    @Test("Zero-delta and counter-reset samples produce zero, not NaN or negative")
    func zeroAndReset() {
        let chip = topology([("CPU", 2, 2)])
        let sample = CPUSampler.compute(
            previous: [CPUTicks(user: 500, system: 500, idle: 500), CPUTicks(user: 0, system: 0, idle: 0)],
            current: [CPUTicks(user: 500, system: 500, idle: 500), CPUTicks(user: 0, system: 0, idle: 0)],
            topology: chip
        )
        #expect(sample.totalPercent == 0)
        #expect(sample.perCorePercent == [0, 0])
        #expect(sample.heatTierPercent == 0)

        let reset = CPUSampler.compute(
            previous: [CPUTicks(user: 900, system: 0, idle: 100)],
            current: [CPUTicks(user: 10, system: 0, idle: 90)],
            topology: topology([("CPU", 1, 1)])
        )
        #expect(reset.totalPercent == 0)
        #expect(reset.perCorePercent == [0])
    }

    @Test("Cores beyond declared tiers join a generic tier instead of being dropped")
    func extraCores() {
        let chip = topology([("Performance", 2, 2)])
        let previous = Array(repeating: CPUTicks(), count: 4)
        var current = Array(repeating: CPUTicks(user: 0, system: 0, idle: 100), count: 4)
        current[2] = CPUTicks(user: 50, system: 0, idle: 50)
        let sample = CPUSampler.compute(previous: previous, current: current, topology: chip)
        #expect(sample.tiers.count == 2)
        #expect(sample.tiers[1].name == "Other")
        #expect(sample.tiers[1].logicalCores == 2)
        #expect(abs(sample.tiers[1].usagePercent - 25) < 0.001)
        #expect(abs(sample.totalPercent - 12.5) < 0.001)
    }
}
