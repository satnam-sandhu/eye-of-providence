import EyeOfProvidenceCore
import Testing

@Suite("CulpritTracker")
struct CulpritTrackerTests {
    private func process(_ pid: Int32, _ name: String, cpu: Double, memory: UInt64 = 100) -> ProcessSample {
        ProcessSample(pid: pid, name: name, cpuPercent: cpu, residentBytes: memory)
    }

    @Test("Processes with the same identity fold into one group with summed CPU and memory")
    func grouping() {
        let tracker = CulpritTracker()
        let identities: [Int32: ProcessIdentity] = [
            1: ProcessIdentity(groupID: "com.example.chrome", displayName: "Chrome", bundlePath: "/Applications/Chrome.app"),
            2: ProcessIdentity(groupID: "com.example.chrome", displayName: "Chrome", bundlePath: "/Applications/Chrome.app"),
            3: ProcessIdentity(groupID: "com.example.chrome", displayName: "Chrome", bundlePath: "/Applications/Chrome.app"),
            4: ProcessIdentity(groupID: "name:helix", displayName: "helix"),
        ]
        let ranked = tracker.update(
            at: 100,
            processes: [
                process(1, "Google Chrome", cpu: 10, memory: 1000),
                process(2, "Google Chrome Helper", cpu: 20, memory: 2000),
                process(3, "Google Chrome Helper", cpu: 5, memory: 3000),
                process(4, "helix", cpu: 4, memory: 500),
            ],
            identities: identities
        )
        #expect(ranked.count == 2)
        #expect(ranked[0].id == "com.example.chrome")
        #expect(ranked[0].name == "Chrome")
        #expect(ranked[0].cpuPercent == 35)
        #expect(ranked[0].memoryBytes == 6000)
        #expect(ranked[0].processCount == 3)
        #expect(ranked[0].bundlePath == "/Applications/Chrome.app")
        #expect(ranked[1].name == "helix")
        #expect(ranked[1].cpuPercent == 4)
    }

    @Test("Missing identities fall back to the process name")
    func fallbackIdentity() {
        let tracker = CulpritTracker()
        let ranked = tracker.update(
            at: 10,
            processes: [process(9, "WindowServer", cpu: 12, memory: 900)],
            identities: [:]
        )
        #expect(ranked.count == 1)
        #expect(ranked[0].id == "name:WindowServer")
        #expect(ranked[0].name == "WindowServer")
        #expect(ranked[0].cpuPercent == 12)
    }

    @Test("Sorting uses the trailing 60 s average, not the instant sample")
    func sustainedAverage() {
        let tracker = CulpritTracker()
        let identities: [Int32: ProcessIdentity] = [
            1: ProcessIdentity(groupID: "clickhouse", displayName: "clickhouse"),
            2: ProcessIdentity(groupID: "safari", displayName: "Safari"),
        ]
        // clickhouse busy for a minute at 100%, safari idle.
        _ = tracker.update(at: 0, processes: [process(1, "clickhouse", cpu: 100), process(2, "Safari", cpu: 1)], identities: identities)
        _ = tracker.update(at: 30, processes: [process(1, "clickhouse", cpu: 100), process(2, "Safari", cpu: 1)], identities: identities)

        // clickhouse drops to 0, safari spikes to 60.
        let first = tracker.update(at: 60, processes: [process(1, "clickhouse", cpu: 0), process(2, "Safari", cpu: 60)], identities: identities)
        #expect(first[0].id == "clickhouse")
        // Average over samples at t=0 and t=30 (still inside the 60 s window? t=0 is exactly 60 s old → included):
        // clickhouse mean over {0:100, 30:100, 60:0} = 66.67, safari = (1+1+60)/3 = 20.67
        #expect(abs(first[0].cpuPercent - (200.0 / 3.0)) < 0.001)
        #expect(first[1].id == "safari")

        // Once the busy samples age out of the window, the spike wins.
        _ = tracker.update(at: 70, processes: [process(1, "clickhouse", cpu: 0), process(2, "Safari", cpu: 60)], identities: identities)
        let later = tracker.update(at: 130, processes: [process(1, "clickhouse", cpu: 0), process(2, "Safari", cpu: 60)], identities: identities)
        #expect(later[0].id == "safari")
        #expect(later.allSatisfy { $0.id != "clickhouse" })
    }

    @Test("Falls back to memory order when nothing reaches 2% sustained CPU")
    func memoryFallback() {
        let tracker = CulpritTracker()
        let identities: [Int32: ProcessIdentity] = [
            1: ProcessIdentity(groupID: "small", displayName: "Small", bundlePath: nil),
            2: ProcessIdentity(groupID: "big", displayName: "Big", bundlePath: nil),
        ]
        let ranked = tracker.update(
            at: 50,
            processes: [
                process(1, "Small", cpu: 1.5, memory: 100_000_000),
                process(2, "Big", cpu: 0.5, memory: 2_000_000_000),
            ],
            identities: identities
        )
        #expect(ranked.map(\.id) == ["big", "small"])
        #expect(ranked[0].cpuPercent == 0.5)
    }

    @Test("Groups that vanish stop being reported")
    func pruning() {
        let tracker = CulpritTracker()
        let identities: [Int32: ProcessIdentity] = [
            1: ProcessIdentity(groupID: "a", displayName: "A"),
            2: ProcessIdentity(groupID: "b", displayName: "B"),
        ]
        let first = tracker.update(at: 0, processes: [process(1, "A", cpu: 20), process(2, "B", cpu: 10)], identities: identities)
        #expect(first.map(\.id) == ["a", "b"])

        let second = tracker.update(at: 1, processes: [process(2, "B", cpu: 10)], identities: identities)
        #expect(second.map(\.id) == ["b"])
    }

    @Test("Memory leaders group by identity and rank by physical footprint")
    func memoryLeaders() {
        let processes = [
            process(1, "Chrome", cpu: 5, memory: 600_000_000),
            process(2, "Chrome Helper", cpu: 10, memory: 400_000_000),
            process(3, "com.apple.Virtualization.VirtualMachine", cpu: 20, memory: 8_400_000_000),
            process(4, "python3.13", cpu: 99, memory: 900_000_000),
        ]
        let identities: [Int32: ProcessIdentity] = [
            1: ProcessIdentity(groupID: "chrome", displayName: "Google Chrome", bundlePath: "/Applications/Google Chrome.app"),
            2: ProcessIdentity(groupID: "chrome", displayName: "Google Chrome", bundlePath: "/Applications/Google Chrome.app"),
            3: ProcessIdentity(groupID: DockerProcessMatcher.groupID, displayName: "Docker Desktop VM", bundlePath: "/Applications/Docker.app"),
        ]
        let leaders = CulpritTracker.memoryLeaders(processes: processes, identities: identities, limit: 2)
        #expect(leaders.count == 2)
        #expect(leaders[0].name == "Docker Desktop VM")
        #expect(leaders[0].memoryBytes == 8_400_000_000)
        #expect(leaders[1].name == "Google Chrome")
        #expect(leaders[1].memoryBytes == 1_000_000_000)
        #expect(leaders[1].processCount == 2)
        #expect(leaders[1].cpuPercent == 15)
        #expect(leaders[1].bundlePath == "/Applications/Google Chrome.app")
    }

    @Test("Averages are capped by the 5-minute window buffer")
    func windowPruning() {
        let tracker = CulpritTracker(windowSeconds: 300, averageSeconds: 60)
        let identities: [Int32: ProcessIdentity] = [1: ProcessIdentity(groupID: "a", displayName: "A")]
        for step in 0...400 {
            _ = tracker.update(at: Double(step), processes: [process(1, "A", cpu: 50)], identities: identities)
        }
        // The 60 s average is still 50 regardless of how much older history exists.
        let ranked = tracker.update(at: 401, processes: [process(1, "A", cpu: 50)], identities: identities)
        #expect(abs(ranked[0].cpuPercent - 50) < 0.0001)
    }
}
