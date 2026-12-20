import EyeOfProvidenceCore
import Foundation
import Testing

@Suite("AlertEngine")
struct AlertEngineTests {
    private let capacity = 400.0 // 4 heat-tier cores × 100

    private func step(
        _ engine: AlertEngine,
        at time: TimeInterval,
        snapshot: MetricsSnapshot = Fixtures.snapshot(),
        culprit: RankedCulprit? = nil,
        isFanless: Bool = true,
        muted: Bool = false
    ) -> AlertNotification? {
        engine.step(
            at: time,
            snapshot: snapshot,
            topCulprit: culprit,
            heatTierCapacityPercent: capacity,
            isFanless: isFanless,
            muted: muted
        )
    }

    @Test("Default configuration: four rules on, charging+warm off")
    func defaults() {
        let config = AlertConfiguration()
        #expect(config.cpuCulprit)
        #expect(config.thermalHigh)
        #expect(config.memoryPressure)
        #expect(config.diskLow)
        #expect(!config.chargingWarm)
        for rule in AlertRule.allCases {
            #expect(config.isEnabled(rule) == (rule != .chargingWarm))
        }
        var changed = config
        changed.setEnabled(.chargingWarm, true)
        #expect(changed.chargingWarm)
        #expect(changed.isEnabled(.chargingWarm))
        #expect(AlertRule.allCases.count == 5)
        #expect(AlertRule.cpuCulprit.title == "CPU culprit")
    }

    @Test("Memory critical fires immediately, once per episode, and records a cleared event")
    func memoryCritical() {
        let engine = AlertEngine()
        let critical = Fixtures.snapshot(memory: Fixtures.memory(pressure: .critical, swapUsedGiB: 3.5))
        let normal = Fixtures.snapshot(memory: Fixtures.memory(pressure: .normal))

        let notification = step(engine, at: 100, snapshot: critical)
        #expect(notification?.rule == .memoryPressure)
        #expect(notification?.level == .high)
        #expect(notification?.title == "Memory pressure is critical")
        #expect(notification?.body.contains("Swap 3.5 GB in use") == true)
        #expect(notification?.body.contains("Close an app or stop containers") == true)
        #expect(engine.events.count == 1)
        #expect(engine.events.first?.clearedAt == nil)

        // Still critical: no repeat while the episode is active.
        #expect(step(engine, at: 105, snapshot: critical) == nil)
        #expect(engine.events.count == 1)

        // Clears the open event.
        #expect(step(engine, at: 110, snapshot: normal) == nil)
        #expect(engine.events.first?.clearedAt == 110)

        // Re-trigger inside the 30-minute cooldown stays silent, even though it is immediate.
        #expect(step(engine, at: 120, snapshot: critical) == nil)
        #expect(step(engine, at: 1899, snapshot: critical) == nil)
        // Cooldown elapsed at 100 + 1800 = 1900.
        let again = step(engine, at: 1900, snapshot: critical)
        #expect(again?.rule == .memoryPressure)
        #expect(engine.events.count == 2)
    }

    @Test("Memory warning needs 2 minutes of sustained pressure")
    func memoryWarningDwell() {
        let engine = AlertEngine()
        let warning = Fixtures.snapshot(memory: Fixtures.memory(pressure: .warning, swapUsedGiB: 3.2))
        #expect(step(engine, at: 0, snapshot: warning) == nil)
        #expect(step(engine, at: 60, snapshot: warning) == nil)
        #expect(step(engine, at: 119.9, snapshot: warning) == nil)
        let fired = step(engine, at: 120, snapshot: warning)
        #expect(fired?.rule == .memoryPressure)
        #expect(fired?.level == .elevated)
        #expect(fired?.title == "Memory pressure warning")
        #expect(fired?.body.contains("stayed at warning for 2 min") == true)
        #expect(fired?.body.contains("Swap 3.2 GB in use") == true)
    }

    @Test("Warning that escalates to critical during its dwell fires immediately")
    func memoryEscalation() {
        let engine = AlertEngine()
        let warning = Fixtures.snapshot(memory: Fixtures.memory(pressure: .warning, swapUsedGiB: 3.0))
        let critical = Fixtures.snapshot(memory: Fixtures.memory(pressure: .critical, swapUsedGiB: 3.9))
        #expect(step(engine, at: 0, snapshot: warning) == nil)
        #expect(step(engine, at: 20, snapshot: warning) == nil)
        let fired = step(engine, at: 30, snapshot: critical)
        #expect(fired?.rule == .memoryPressure)
        #expect(fired?.title == "Memory pressure is critical")
        #expect(fired?.level == .high)
    }

    @Test("Memory critical without swap omits the swap phrase")
    func memoryCriticalNoSwap() {
        let engine = AlertEngine()
        let critical = Fixtures.snapshot(memory: Fixtures.memory(pressure: .critical, swapUsedGiB: 0))
        let fired = step(engine, at: 0, snapshot: critical)
        #expect(fired?.body.contains("Swap") == false)
        #expect(fired?.body.contains("8.0 of 16 GB used") == true)
        #expect(fired?.body.contains("Close an app or stop containers") == true)
    }

    @Test("Thermal high fires after 2 minutes from state or die temperature")
    func thermalHighDwell() {
        let engine = AlertEngine()
        let serious = Fixtures.snapshot(thermal: Fixtures.thermal(state: .serious, die: 90))
        #expect(step(engine, at: 0, snapshot: serious) == nil)
        #expect(step(engine, at: 119, snapshot: serious) == nil)
        let fired = step(engine, at: 120, snapshot: serious, culprit: Fixtures.culprit(name: "clickhouse", cpu: 280))
        #expect(fired?.rule == .thermalHigh)
        #expect(fired?.level == .high)
        #expect(fired?.title == "Your Mac is running hot")
        #expect(fired?.body.contains("Thermal state serious") == true)
        #expect(fired?.body.contains("CPU die 90°C") == true)
        #expect(fired?.body.contains("for 2 min") == true)
        #expect(fired?.body.contains("Main load: clickhouse (280%)") == true)
    }

    @Test("Die-temperature threshold depends on fanless vs fanned profiles")
    func thermalFanlessVsFanned() {
        // Fanless threshold is 100 °C on the typical CPU die temperature.
        let fanless = AlertEngine()
        let warmDie = Fixtures.snapshot(thermal: Fixtures.thermal(state: .nominal, die: 96))
        #expect(step(fanless, at: 0, snapshot: warmDie, isFanless: true) == nil)
        #expect(step(fanless, at: 500, snapshot: warmDie, isFanless: true) == nil)
        let fanlessHot = Fixtures.snapshot(thermal: Fixtures.thermal(state: .nominal, die: 100.2))
        #expect(step(fanless, at: 501, snapshot: fanlessHot, isFanless: true) == nil)
        #expect(step(fanless, at: 621, snapshot: fanlessHot, isFanless: true)?.rule == .thermalHigh)

        // Fanned threshold is 104 °C: 100.5 °C does not fire.
        let fanned = AlertEngine()
        #expect(step(fanned, at: 0, snapshot: fanlessHot, isFanless: false) == nil)
        #expect(step(fanned, at: 500, snapshot: fanlessHot, isFanless: false) == nil)
        let hotter = Fixtures.snapshot(thermal: Fixtures.thermal(state: .nominal, die: 104.5))
        #expect(step(fanned, at: 501, snapshot: hotter, isFanless: false) == nil)
        #expect(step(fanned, at: 621, snapshot: hotter, isFanless: false)?.rule == .thermalHigh)
    }

    @Test("CPU culprit needs 85% of heat-tier capacity for 5 minutes")
    func cpuCulprit() {
        let engine = AlertEngine()
        let below = Fixtures.culprit(id: "docker", name: "Docker Desktop VM", cpu: 339)
        // 339 < 340 (85% of 400) → never fires.
        for t in stride(from: 0.0, through: 600.0, by: 100.0) {
            #expect(step(engine, at: t, culprit: below) == nil)
        }

        let engine2 = AlertEngine()
        let busyChildren = Fixtures.culprit(id: "docker", name: "Docker Desktop VM", cpu: 400)
        let withChild = busyChildren.withChildren([
            CulpritChild(id: "c1", name: "clickhouse", cpuPercent: 360, memoryBytes: 3_000_000_000),
        ])
        #expect(step(engine2, at: 0, culprit: withChild) == nil)
        #expect(step(engine2, at: 150, culprit: withChild) == nil)
        #expect(step(engine2, at: 299, culprit: withChild) == nil)
        let fired = step(engine2, at: 300, culprit: withChild)
        #expect(fired?.rule == .cpuCulprit)
        #expect(fired?.level == .high)
        #expect(fired?.title == "Docker Desktop VM is pegging the CPU")
        #expect(fired?.body.contains("averaged 400% CPU for 5 min") == true)
        #expect(fired?.body.contains("100% of your performance cores") == true)
        #expect(fired?.body.contains("Busiest container: clickhouse (360%)") == true)
    }

    @Test("CPU culprit respects cooldown and clear + 10 minutes before re-arming")
    func cpuCooldownAndRearm() {
        let engine = AlertEngine()
        let busy = Fixtures.culprit(id: "docker", name: "Docker Desktop VM", cpu: 400)
        let idle = Fixtures.culprit(id: "docker", name: "Docker Desktop VM", cpu: 10)

        #expect(step(engine, at: 0, culprit: busy) == nil)
        #expect(step(engine, at: 300, culprit: busy)?.rule == .cpuCulprit)
        #expect(engine.events.count == 1)
        // Still busy: no repeat.
        #expect(step(engine, at: 400, culprit: busy) == nil)
        #expect(step(engine, at: 2000, culprit: busy) == nil)

        // Clears at 2100; busy again at 2200 (only 100 s clear → not re-armed).
        #expect(step(engine, at: 2100, culprit: idle) == nil)
        #expect(engine.events.first?.clearedAt == 2100)
        #expect(step(engine, at: 2200, culprit: busy) == nil)
        // That blip reset the clear timer: it has to clear for 600 s again.
        #expect(step(engine, at: 2300, culprit: idle) == nil)
        #expect(step(engine, at: 2600, culprit: busy) == nil)
        #expect(step(engine, at: 2700, culprit: idle) == nil)
        #expect(step(engine, at: 3299, culprit: idle) == nil)
        // Cleared for 599 s; next tick at 3300 isn't evaluated with busy yet.
        #expect(step(engine, at: 3300, culprit: idle) == nil) // 600 s → re-armed
        #expect(step(engine, at: 3301, culprit: busy) == nil)   // dwell starts
        // Cooldown still active at 3301 + 300 = 3601? Last fired 300, cooldown 1800 → 2100, so allowed.
        let refired = step(engine, at: 3601, culprit: busy)
        #expect(refired?.rule == .cpuCulprit)
        #expect(engine.events.count == 2)
    }

    @Test("Disk low fires after 10 minutes and repeats at most once per 24 hours")
    func diskLow() {
        let engine = AlertEngine()
        let low = Fixtures.snapshot(disk: Fixtures.disk(available: 9_000_000_000, total: 500_000_000_000, docker: 31_000_000_000))
        let healthy = Fixtures.snapshot(disk: Fixtures.disk(available: 200_000_000_000, total: 500_000_000_000))
        #expect(step(engine, at: 0, snapshot: low) == nil)
        #expect(step(engine, at: 599, snapshot: low) == nil)
        let fired = step(engine, at: 600, snapshot: low)
        #expect(fired?.rule == .diskLow)
        #expect(fired?.level == .elevated)
        #expect(fired?.title == "Disk space is low")
        #expect(fired?.body.contains("Only 9.0 GB free on /.") == true)
        #expect(fired?.body.contains("Docker disk image: 31.0 GB.") == true)

        // Still low, inside 24 h: silent.
        #expect(step(engine, at: 86_999, snapshot: low) == nil)
        // 24 h after firing: reminds once more while still low.
        let again = step(engine, at: 87_000, snapshot: low)
        #expect(again?.rule == .diskLow)
        #expect(engine.events.count == 2)
        #expect(engine.events[0].clearedAt == 87_000)

        // Percentage rule: 40 GB free on a 500 GB disk = 8% < 10%.
        let percentEngine = AlertEngine()
        let small = Fixtures.snapshot(disk: Fixtures.disk(available: 40_000_000_000, total: 500_000_000_000))
        #expect(step(percentEngine, at: 0, snapshot: small) == nil)
        #expect(step(percentEngine, at: 600, snapshot: small)?.rule == .diskLow)

        // Healthy disk never fires.
        let healthyEngine = AlertEngine()
        #expect(step(healthyEngine, at: 0, snapshot: healthy) == nil)
        #expect(step(healthyEngine, at: 1200, snapshot: healthy) == nil)
    }

    @Test("Charging + warm is tracked but silent by default, and fires after 10 minutes when enabled")
    func chargingWarm() {
        let snapshot = Fixtures.snapshot(
            thermal: Fixtures.thermal(state: .fair, die: 82),
            battery: Fixtures.battery(charging: true)
        )
        let defaultsOff = AlertEngine()
        #expect(step(defaultsOff, at: 0, snapshot: snapshot) == nil)
        #expect(step(defaultsOff, at: 600, snapshot: snapshot) == nil)
        #expect(step(defaultsOff, at: 1200, snapshot: snapshot) == nil)

        let enabled = AlertEngine(configuration: AlertConfiguration(chargingWarm: true))
        #expect(step(enabled, at: 0, snapshot: snapshot) == nil)
        #expect(step(enabled, at: 599, snapshot: snapshot) == nil)
        let fired = step(enabled, at: 600, snapshot: snapshot)
        #expect(fired?.rule == .chargingWarm)
        #expect(fired?.level == .elevated)
        #expect(fired?.title == "Charging while warm")
        #expect(fired?.body.contains("CPU die 82°C") == true)
        #expect(fired?.body.contains("for 10 min") == true)
        #expect(fired?.body.contains("Unplugging can reduce heat.") == true)

        // On battery but warm, or charging but cool: never fires.
        let coolCharging = Fixtures.snapshot(thermal: Fixtures.thermal(state: .nominal, die: 60), battery: Fixtures.battery(charging: true))
        let engine = AlertEngine(configuration: AlertConfiguration(chargingWarm: true))
        for t in stride(from: 0.0, through: 1000.0, by: 100.0) {
            #expect(step(engine, at: t, snapshot: coolCharging) == nil)
        }
        let warmOnBattery = Fixtures.snapshot(thermal: Fixtures.thermal(state: .fair, die: 82), battery: Fixtures.battery(charging: false))
        for t in stride(from: 0.0, through: 1000.0, by: 100.0) {
            #expect(step(engine, at: t, snapshot: warmOnBattery) == nil)
        }
    }

    @Test("Global rate limit spaces notifications 15 minutes apart, highest priority first")
    func globalRateLimitAndPriority() {
        let engine = AlertEngine()
        let snapshot = Fixtures.snapshot(
            memory: Fixtures.memory(pressure: .warning, swapUsedGiB: 3.0),
            thermal: Fixtures.thermal(state: .serious, die: 90),
            battery: Fixtures.battery(charging: false)
        )
        let culprit = Fixtures.culprit(id: "docker", name: "Docker Desktop VM", cpu: 400)

        // Both thermal (dwell 120) and memory warning (dwell 120) become ready at t=120;
        // thermal has higher priority. CPU culprit (dwell 300) joins later.
        var fired: [(TimeInterval, AlertRule)] = []
        for t in stride(from: 0.0, through: 2000.0, by: 10.0) {
            if let note = step(engine, at: t, snapshot: snapshot, culprit: culprit) {
                fired.append((t, note.rule))
            }
        }
        #expect(fired.map(\.1) == [.thermalHigh, .memoryPressure, .cpuCulprit])
        #expect(fired[0].0 == 120)
        #expect(fired[1].0 == 1020) // 120 + 900
        #expect(fired[2].0 == 1920) // 1020 + 900
        #expect(engine.events.count == 3)
    }

    @Test("Muted engine records nothing and fires nothing; unmuting can fire the pending condition")
    func muted() {
        let engine = AlertEngine()
        let critical = Fixtures.snapshot(memory: Fixtures.memory(pressure: .critical, swapUsedGiB: 3.5))
        #expect(step(engine, at: 100, snapshot: critical, muted: true) == nil)
        #expect(engine.events.isEmpty)
        // Condition started at 100 and is still active when unmuted: fires now.
        let fired = step(engine, at: 130, snapshot: critical, muted: false)
        #expect(fired?.rule == .memoryPressure)
        #expect(engine.events.count == 1)
    }

    @Test("Disabled rules never fire; enabling starts from the current condition")
    func disabledRule() {
        let config = AlertConfiguration(thermalHigh: false)
        let engine = AlertEngine(configuration: config)
        let serious = Fixtures.snapshot(thermal: Fixtures.thermal(state: .serious, die: 90))
        #expect(step(engine, at: 0, snapshot: serious) == nil)
        #expect(step(engine, at: 200, snapshot: serious) == nil)
        #expect(engine.events.isEmpty)

        engine.configuration.thermalHigh = true
        #expect(step(engine, at: 210, snapshot: serious)?.rule == .thermalHigh)
    }

    @Test("Cleared events are pruned after 24 hours; open events stay")
    func retention() {
        let engine = AlertEngine()
        let critical = Fixtures.snapshot(memory: Fixtures.memory(pressure: .critical, swapUsedGiB: 3.0))
        let normal = Fixtures.snapshot()
        #expect(step(engine, at: 100, snapshot: critical) != nil)
        #expect(step(engine, at: 200, snapshot: normal) == nil)
        #expect(engine.events.first?.clearedAt == 200)
        // 24 h after clearing (200 + 86400 = 86600) the event is still kept; one tick later it is pruned.
        #expect(step(engine, at: 86_599, snapshot: normal) == nil)
        #expect(engine.events.count == 1)
        #expect(step(engine, at: 86_601, snapshot: normal) == nil)
        #expect(engine.events.isEmpty)

        // An open (still-firing) event is not pruned no matter how old.
        let longEngine = AlertEngine()
        #expect(step(longEngine, at: 0, snapshot: critical) != nil)
        #expect(step(longEngine, at: 200_000, snapshot: critical) == nil)
        #expect(longEngine.events.count == 1)
        #expect(longEngine.events.first?.clearedAt == nil)
    }

    @Test("Recent events are newest first")
    func recentEvents() {
        let engine = AlertEngine()
        let critical = Fixtures.snapshot(memory: Fixtures.memory(pressure: .critical, swapUsedGiB: 3.0))
        let normal = Fixtures.snapshot()
        _ = step(engine, at: 100, snapshot: critical)
        _ = step(engine, at: 110, snapshot: normal)
        _ = step(engine, at: 2000, snapshot: critical)
        let recent = engine.recentEvents(limit: 5)
        #expect(recent.map(\.firedAt) == [2000, 100])
        #expect(recent[0].clearedAt == nil)
        #expect(recent[1].clearedAt == 110)
        #expect(engine.recentEvents(limit: 1).count == 1)
    }
}
