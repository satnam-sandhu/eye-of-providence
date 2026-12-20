import EyeOfProvidenceCore
import Testing

@Suite("Status thresholds")
struct StatusThresholdTests {
    @Test("CPU uses heat-tier percentages: <50 normal, 50–85 elevated, >85 high")
    func cpuLevels() {
        #expect(StatusEngine.cpuLevel(heatTierPercent: 0) == .normal)
        #expect(StatusEngine.cpuLevel(heatTierPercent: 49.9) == .normal)
        #expect(StatusEngine.cpuLevel(heatTierPercent: 50.0) == .elevated)
        #expect(StatusEngine.cpuLevel(heatTierPercent: 85.0) == .elevated)
        #expect(StatusEngine.cpuLevel(heatTierPercent: 85.1) == .high)
        #expect(StatusEngine.cpuLevel(heatTierPercent: 100.0) == .high)
    }

    @Test("Memory maps OS pressure levels directly")
    func memoryLevels() {
        #expect(StatusEngine.memoryLevel(pressure: .normal) == .normal)
        #expect(StatusEngine.memoryLevel(pressure: .warning) == .elevated)
        #expect(StatusEngine.memoryLevel(pressure: .critical) == .high)
    }

    @Test("Thermal combines OS state and typical CPU die temperature (fanless profile)")
    func thermalFanless() {
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: nil) == .normal)
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: 81.9) == .normal)
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: 82.0) == .elevated)
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: 99.9) == .elevated)
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: 100.0) == .high)
        #expect(StatusEngine.thermalLevel(state: .fair, hottestDieC: nil) == .elevated)
        #expect(StatusEngine.thermalLevel(state: .fair, hottestDieC: 100.5) == .high)
        #expect(StatusEngine.thermalLevel(state: .serious, hottestDieC: 60.0) == .high)
        #expect(StatusEngine.thermalLevel(state: .critical, hottestDieC: nil) == .high)
    }

    @Test("Fanned Macs get extra die-temperature headroom")
    func thermalFanned() {
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: 88.0, isFanless: false) == .normal)
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: 90.0, isFanless: false) == .elevated)
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: 103.9, isFanless: false) == .elevated)
        #expect(StatusEngine.thermalLevel(state: .nominal, hottestDieC: 104.0, isFanless: false) == .high)
    }

    @Test("Disk: normal needs >15 GB and >10% free; <5 GB is high")
    func diskLevels() {
        let total: UInt64 = 500_000_000_000
        #expect(StatusEngine.diskLevel(availableBytes: 60_000_000_000, totalBytes: total) == .normal) // 12% free
        #expect(StatusEngine.diskLevel(availableBytes: 250_000_000_000, totalBytes: total) == .normal)
        #expect(StatusEngine.diskLevel(availableBytes: 40_000_000_000, totalBytes: total) == .elevated) // 8% free
        #expect(StatusEngine.diskLevel(availableBytes: 20_000_000_000, totalBytes: 100_000_000_000) == .normal) // 20% free
        #expect(StatusEngine.diskLevel(availableBytes: 12_000_000_000, totalBytes: total) == .elevated)
        #expect(StatusEngine.diskLevel(availableBytes: 5_000_000_000, totalBytes: total) == .elevated)
        #expect(StatusEngine.diskLevel(availableBytes: 4_999_999_999, totalBytes: total) == .high)
        #expect(StatusEngine.diskLevel(availableBytes: 0, totalBytes: 0) == .high)
    }
}

@Suite("Dwell and hysteresis")
struct DwellTests {
    private let thresholds = StatusThresholds() // 15 s escalate, 60 s clear

    @Test("Escalation requires the condition to hold for the dwell window")
    func escalate() {
        var dwell = DwellState()
        #expect(dwell.update(raw: .elevated, at: 100, thresholds: thresholds) == .normal)
        #expect(dwell.update(raw: .elevated, at: 110, thresholds: thresholds) == .normal)
        #expect(dwell.update(raw: .elevated, at: 114.9, thresholds: thresholds) == .normal)
        #expect(dwell.update(raw: .elevated, at: 115, thresholds: thresholds) == .elevated)
    }

    @Test("A spike shorter than the dwell never changes the stable state")
    func shortSpike() {
        var dwell = DwellState()
        #expect(dwell.update(raw: .high, at: 0, thresholds: thresholds) == .normal)
        #expect(dwell.update(raw: .high, at: 10, thresholds: thresholds) == .normal)
        #expect(dwell.update(raw: .normal, at: 11, thresholds: thresholds) == .normal)
        // The pending escalation was cancelled; a new spike starts from zero.
        #expect(dwell.update(raw: .high, at: 12, thresholds: thresholds) == .normal)
        #expect(dwell.update(raw: .high, at: 26, thresholds: thresholds) == .normal)
        #expect(dwell.update(raw: .high, at: 27, thresholds: thresholds) == .high)
    }

    @Test("Clearing takes the longer 60 s dwell")
    func clear() {
        var dwell = DwellState(stable: .elevated)
        #expect(dwell.update(raw: .normal, at: 100, thresholds: thresholds) == .elevated)
        #expect(dwell.update(raw: .normal, at: 159, thresholds: thresholds) == .elevated)
        #expect(dwell.update(raw: .normal, at: 160, thresholds: thresholds) == .normal)
    }

    @Test("Escalation can climb from elevated to high without dropping to normal")
    func climb() {
        var dwell = DwellState(stable: .normal)
        dwell.update(raw: .elevated, at: 0, thresholds: thresholds)
        #expect(dwell.update(raw: .elevated, at: 15, thresholds: thresholds) == .elevated)
        dwell.update(raw: .high, at: 20, thresholds: thresholds)
        #expect(dwell.update(raw: .high, at: 30, thresholds: thresholds) == .elevated)
        #expect(dwell.update(raw: .high, at: 35, thresholds: thresholds) == .high)
        // A dip while high does not immediately clear or downgrade; it clears
        // only after the 60 s clear dwell has elapsed.
        dwell.update(raw: .elevated, at: 40, thresholds: thresholds)
        #expect(dwell.update(raw: .elevated, at: 60, thresholds: thresholds) == .high)
        #expect(dwell.update(raw: .elevated, at: 99, thresholds: thresholds) == .high)
        #expect(dwell.update(raw: .elevated, at: 100, thresholds: thresholds) == .elevated)
    }

    @Test("bypassDwell applies immediately (critical memory)")
    func bypass() {
        var dwell = DwellState()
        #expect(dwell.update(raw: .high, at: 0, thresholds: thresholds, bypassDwell: true) == .high)
        #expect(dwell.update(raw: .high, at: 1, thresholds: thresholds, bypassDwell: true) == .high)
    }
}

@Suite("StatusEngine step")
struct StatusEngineStepTests {
    @Test("Sustained heat turns CPU elevated then high only after dwell windows")
    func sustainedHeat() {
        let engine = StatusEngine()
        let loaded = Fixtures.snapshot(cpu: Fixtures.cpu(total: 40, heat: 60), uptime: 0)
        let hot = Fixtures.snapshot(cpu: Fixtures.cpu(total: 60, heat: 90), uptime: 0)
        // 60% heat tier is "elevated": needs 15 s of continuous load.
        #expect(engine.step(at: 0, snapshot: loaded, heatTierAverage1m: 60).cpu.level == .normal)
        #expect(engine.step(at: 14, snapshot: loaded, heatTierAverage1m: 60).cpu.level == .normal)
        #expect(engine.step(at: 15, snapshot: loaded, heatTierAverage1m: 60).cpu.level == .elevated)
        #expect(engine.step(at: 29, snapshot: loaded, heatTierAverage1m: 60).cpu.level == .elevated)
        // Climbing to 90% (high) needs its own 15 s dwell from t = 30.
        #expect(engine.step(at: 30, snapshot: hot, heatTierAverage1m: 90).cpu.level == .elevated)
        #expect(engine.step(at: 44, snapshot: hot, heatTierAverage1m: 90).cpu.level == .elevated)
        #expect(engine.step(at: 45, snapshot: hot, heatTierAverage1m: 90).cpu.level == .high)
    }

    @Test("Memory critical bypasses dwell; warning does not")
    func memoryDwell() {
        let engine = StatusEngine()
        let warning = Fixtures.snapshot(memory: Fixtures.memory(pressure: .warning), uptime: 0)
        #expect(engine.step(at: 0, snapshot: warning, heatTierAverage1m: 10).memory.level == .normal)
        #expect(engine.step(at: 15, snapshot: warning, heatTierAverage1m: 10).memory.level == .elevated)
        #expect(engine.step(at: 15, snapshot: warning, heatTierAverage1m: 10).memory.word == "Warning")

        let criticalEngine = StatusEngine()
        let critical = Fixtures.snapshot(memory: Fixtures.memory(pressure: .critical), uptime: 0)
        let statuses = criticalEngine.step(at: 0, snapshot: critical, heatTierAverage1m: 10)
        #expect(statuses.memory.level == .high)
        #expect(statuses.worst == .high)
    }

    @Test("Uses the 1-minute heat-tier average when supplied, falling back to instant")
    func heatAverageOverride() {
        let engine = StatusEngine()
        let cool = Fixtures.snapshot(cpu: Fixtures.cpu(total: 10, heat: 10), uptime: 0)
        // The instantaneous sample is cool, but the 1-minute average is elevated.
        #expect(engine.step(at: 0, snapshot: cool, heatTierAverage1m: 60).cpu.level == .normal)
        #expect(engine.step(at: 15, snapshot: cool, heatTierAverage1m: 60).cpu.level == .elevated)
        // Once the average crosses into high it escalates after its own dwell.
        #expect(engine.step(at: 20, snapshot: cool, heatTierAverage1m: 90).cpu.level == .elevated)
        #expect(engine.step(at: 35, snapshot: cool, heatTierAverage1m: 90).cpu.level == .high)

        let other = StatusEngine()
        let hot = Fixtures.snapshot(cpu: Fixtures.cpu(total: 50, heat: 60), uptime: 0)
        #expect(other.step(at: 0, snapshot: hot, heatTierAverage1m: nil).cpu.level == .normal)
        #expect(other.step(at: 15, snapshot: hot, heatTierAverage1m: nil).cpu.level == .elevated)
    }

    @Test("Thermal state Fair escalates after 15 s and reports the OS word")
    func thermalDwell() {
        let engine = StatusEngine()
        let warm = Fixtures.snapshot(thermal: Fixtures.thermal(state: .fair, die: 70), uptime: 0)
        let first = engine.step(at: 0, snapshot: warm, heatTierAverage1m: 10)
        #expect(first.thermal.level == .normal)
        #expect(first.thermal.word == "Fair")
        #expect(engine.step(at: 15, snapshot: warm, heatTierAverage1m: 10).thermal.level == .elevated)
    }
}
