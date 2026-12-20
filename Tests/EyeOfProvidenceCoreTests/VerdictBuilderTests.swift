import EyeOfProvidenceCore
import Testing

@Suite("VerdictBuilder")
struct VerdictBuilderTests {
    @Test("Hot template names temperature, culprit and charging")
    func hot() {
        let builder = VerdictBuilder()
        let snapshot = Fixtures.snapshot(
            thermal: Fixtures.thermal(state: .serious, die: 96.4),
            battery: Fixtures.battery(charging: true)
        )
        let verdict = builder.make(
            at: 100,
            snapshot: snapshot,
            statuses: Fixtures.statuses(thermal: .high),
            heatTierPercent: 92,
            topCulprit: Fixtures.culprit(name: "Docker Desktop VM", cpu: 412)
        )
        #expect(verdict.text == "Hot: 96° · Docker Desktop VM 412% · charging")
        #expect(verdict.level == .high)
    }

    @Test("Hot without culprit or charging stays short; missing sensor uses state word")
    func hotShort() {
        let builder = VerdictBuilder()
        let snapshot = Fixtures.snapshot(
            thermal: Fixtures.thermal(state: .serious, die: nil),
            battery: Fixtures.battery(charging: false)
        )
        let verdict = builder.make(
            at: 100,
            snapshot: snapshot,
            statuses: Fixtures.statuses(thermal: .high),
            heatTierPercent: 20,
            topCulprit: nil
        )
        #expect(verdict.text == "Hot: serious")
    }

    @Test("Warm template tracks how long the culprit has been dominant")
    func warmDuration() {
        let builder = VerdictBuilder()
        let snapshot = Fixtures.snapshot(thermal: Fixtures.thermal(state: .fair, die: 72))
        let culprit = Fixtures.culprit(id: "clickhouse", name: "clickhouse", cpu: 280, memoryGiB: 3.1)
        let statuses = Fixtures.statuses(thermal: .elevated)

        let first = builder.make(at: 100, snapshot: snapshot, statuses: statuses, heatTierPercent: 60, topCulprit: culprit)
        #expect(first.text == "Warm: clickhouse 280%")
        #expect(first.level == .elevated)

        let later = builder.make(at: 220, snapshot: snapshot, statuses: statuses, heatTierPercent: 60, topCulprit: culprit)
        #expect(later.text == "Warm: clickhouse 280% for 2 min")

        let charging = builder.make(
            at: 280,
            snapshot: Fixtures.snapshot(thermal: Fixtures.thermal(state: .fair, die: 72), battery: Fixtures.battery(charging: true)),
            statuses: statuses,
            heatTierPercent: 60,
            topCulprit: culprit
        )
        #expect(charging.text == "Warm: clickhouse 280% for 3 min · charging")
    }

    @Test("Warm without an active culprit uses temperature and charging")
    func warmNoCulprit() {
        let builder = VerdictBuilder()
        let snapshot = Fixtures.snapshot(
            thermal: Fixtures.thermal(state: .fair, die: 61.2),
            battery: Fixtures.battery(charging: true)
        )
        let verdict = builder.make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(thermal: .elevated),
            heatTierPercent: 30,
            topCulprit: Fixtures.culprit(name: "Safari", cpu: 1.0)
        )
        #expect(verdict.text == "Warm: 61° · charging")
    }

    @Test("Memory pressure templates include swap when present")
    func memory() {
        let snapshot = Fixtures.snapshot(memory: Fixtures.memory(pressure: .warning, swapUsedGiB: 3.2))
        let warning = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(memory: .elevated),
            heatTierPercent: 10,
            topCulprit: nil
        )
        #expect(warning.text == "Sluggish risk: memory pressure warning · swap 3.2 GB")
        #expect(warning.level == .elevated)

        let criticalSnapshot = Fixtures.snapshot(memory: Fixtures.memory(pressure: .critical, swapUsedGiB: 3.9))
        let critical = VerdictBuilder().make(
            at: 0,
            snapshot: criticalSnapshot,
            statuses: Fixtures.statuses(memory: .high),
            heatTierPercent: 10,
            topCulprit: nil
        )
        #expect(critical.text == "Sluggish risk: memory pressure critical · swap 3.9 GB")
        #expect(critical.level == .high)

        let noSwapSnapshot = Fixtures.snapshot(memory: Fixtures.memory(pressure: .warning, swapUsedGiB: 0))
        let noSwap = VerdictBuilder().make(
            at: 0,
            snapshot: noSwapSnapshot,
            statuses: Fixtures.statuses(memory: .elevated),
            heatTierPercent: 10,
            topCulprit: nil
        )
        #expect(noSwap.text == "Sluggish risk: memory pressure warning")
    }

    @Test("Sustained CPU without thermal elevation is a heavy-load verdict")
    func cpuHigh() {
        let snapshot = Fixtures.snapshot(thermal: Fixtures.thermal(state: .nominal, die: 70))
        let verdict = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(cpu: .high),
            heatTierPercent: 88,
            topCulprit: Fixtures.culprit(name: "clickhouse", cpu: 300)
        )
        #expect(verdict.text == "Heavy load: clickhouse 300%")
        #expect(verdict.level == .high)

        let noCulprit = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(cpu: .high),
            heatTierPercent: 88,
            topCulprit: nil
        )
        #expect(noCulprit.text == "Heavy load: performance tier at 88%")
    }

    @Test("Disk template names free space and Docker image size")
    func disk() {
        let snapshot = Fixtures.snapshot(
            disk: Fixtures.disk(available: 12_000_000_000, total: 500_000_000_000, docker: 31_100_000_000)
        )
        let verdict = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(disk: .elevated),
            heatTierPercent: 10,
            topCulprit: nil
        )
        #expect(verdict.text == "Disk tight: 12.0 GB free · Docker image 31.1 GB")
        #expect(verdict.level == .elevated)
    }

    @Test("Priority: thermal high beats memory critical; memory critical beats CPU high")
    func priority() {
        let snapshot = Fixtures.snapshot(
            memory: Fixtures.memory(pressure: .critical, swapUsedGiB: 3.5),
            thermal: Fixtures.thermal(state: .critical, die: 97),
            battery: Fixtures.battery(charging: false)
        )
        let thermalWins = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(cpu: .high, memory: .high, thermal: .high, disk: .normal),
            heatTierPercent: 95,
            topCulprit: nil
        )
        #expect(thermalWins.text.hasPrefix("Hot:"))

        let memoryWins = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(cpu: .high, memory: .high, thermal: .normal, disk: .normal),
            heatTierPercent: 95,
            topCulprit: nil
        )
        #expect(memoryWins.text.hasPrefix("Sluggish risk: memory pressure critical"))
    }

    @Test("Memory verdict names the biggest holder when supplied and meaningful")
    func memoryWithHolder() {
        let snapshot = Fixtures.snapshot(memory: Fixtures.memory(pressure: .warning, swapUsedGiB: 4.5))
        let holder = Fixtures.culprit(id: "docker", name: "Docker Desktop VM", cpu: 12, memoryGiB: 8.2)
        let verdict = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(memory: .elevated),
            heatTierPercent: 20,
            topCulprit: nil,
            topMemoryCulprit: holder
        )
        #expect(verdict.text == "Sluggish risk: memory pressure warning · swap 4.5 GB — biggest: Docker Desktop VM 8.2 GB")

        // Tiny holders are not named.
        let small = Fixtures.culprit(id: "tiny", name: "Tiny", cpu: 1, memoryGiB: 0.2)
        let plain = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(memory: .elevated),
            heatTierPercent: 20,
            topCulprit: nil,
            topMemoryCulprit: small
        )
        #expect(plain.text == "Sluggish risk: memory pressure warning · swap 4.5 GB")

        // With a Docker VM summary, the memory verdict explains the reserved limit vs container usage.
        let dockerHolder = Fixtures.culprit(id: DockerProcessMatcher.groupID, name: "Docker Desktop VM", cpu: 12, memoryGiB: 8.2)
        let dockerSummary = DockerMemorySummary(
            limitBytes: 8_319_438_848,
            containersUsedBytes: UInt64(2.0 * 1_073_741_824)
        )
        let dockerVerdict = VerdictBuilder().make(
            at: 0,
            snapshot: snapshot,
            statuses: Fixtures.statuses(memory: .elevated),
            heatTierPercent: 20,
            topCulprit: nil,
            topMemoryCulprit: dockerHolder,
            dockerMemory: dockerSummary
        )
        #expect(dockerVerdict.text == "Sluggish risk: memory pressure warning · swap 4.5 GB — Docker VM: 7.7 GB limit, containers use 2.0 GB")
    }

    @Test("Memory warning outranks a cool-die fair thermal state, but a hot die still leads")
    func warmVsMemoryPriority() {
        let warmFairCool = Fixtures.snapshot(
            memory: Fixtures.memory(pressure: .warning, swapUsedGiB: 4.5),
            thermal: Fixtures.thermal(state: .fair, die: 60.7)
        )
        let memoryWins = VerdictBuilder().make(
            at: 0,
            snapshot: warmFairCool,
            statuses: Fixtures.statuses(memory: .elevated, thermal: .elevated),
            heatTierPercent: 48,
            topCulprit: Fixtures.culprit(id: "chrome", name: "Google Chrome", cpu: 66.0)
        )
        #expect(memoryWins.text == "Sluggish risk: memory pressure warning · swap 4.5 GB")
        #expect(memoryWins.level == .elevated)

        let warmFairHot = Fixtures.snapshot(
            memory: Fixtures.memory(pressure: .warning, swapUsedGiB: 4.5),
            thermal: Fixtures.thermal(state: .fair, die: 88)
        )
        let warmWins = VerdictBuilder().make(
            at: 0,
            snapshot: warmFairHot,
            statuses: Fixtures.statuses(memory: .elevated, thermal: .elevated),
            heatTierPercent: 75,
            topCulprit: Fixtures.culprit(id: "chrome", name: "Google Chrome", cpu: 66.0)
        )
        #expect(warmWins.text == "Warm: Google Chrome 66%")
    }

    @Test("All-good state names the top consumer above 2% or counts quiet time")
    func allGood() {
        let builder = VerdictBuilder()
        let snapshot = Fixtures.snapshot()

        let busy = builder.make(
            at: 100,
            snapshot: snapshot,
            statuses: .allNormal,
            heatTierPercent: 10,
            topCulprit: Fixtures.culprit(name: "Safari", cpu: 3.0)
        )
        #expect(busy.text == "All good · top consumer is Safari at 3.0%")
        #expect(busy.level == .normal)

        let quietStart = builder.make(at: 200, snapshot: snapshot, statuses: .allNormal, heatTierPercent: 5, topCulprit: nil)
        #expect(quietStart.text == "All good")

        let quiet5s = builder.make(at: 205, snapshot: snapshot, statuses: .allNormal, heatTierPercent: 5, topCulprit: nil)
        #expect(quiet5s.text == "All good · quiet for 5 s")

        let quiet5min = builder.make(at: 500, snapshot: snapshot, statuses: .allNormal, heatTierPercent: 5, topCulprit: nil)
        #expect(quiet5min.text == "All good · quiet for 5 min")

        // A new active consumer breaks the quiet streak.
        let interrupted = builder.make(
            at: 510,
            snapshot: snapshot,
            statuses: .allNormal,
            heatTierPercent: 5,
            topCulprit: Fixtures.culprit(name: "Safari", cpu: 4.0)
        )
        #expect(interrupted.text == "All good · top consumer is Safari at 4.0%")
        let resumed = builder.make(at: 520, snapshot: snapshot, statuses: .allNormal, heatTierPercent: 5, topCulprit: nil)
        #expect(resumed.text == "All good")
    }
}
