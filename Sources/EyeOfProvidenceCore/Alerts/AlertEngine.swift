import Foundation

public enum AlertRule: String, Sendable, Codable, CaseIterable, Identifiable {
    case cpuCulprit
    case thermalHigh
    case memoryPressure
    case diskLow
    case chargingWarm

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cpuCulprit: return "CPU culprit"
        case .thermalHigh: return "Thermal high"
        case .memoryPressure: return "Memory pressure"
        case .diskLow: return "Disk low"
        case .chargingWarm: return "Charging + warm"
        }
    }

    public var summary: String {
        switch self {
        case .cpuCulprit: return "A group uses 85% of the heat-tier cores for 5 minutes"
        case .thermalHigh: return "Thermal state serious/critical or die ≥ 95 °C for 2 minutes"
        case .memoryPressure: return "Memory pressure warning for 2 minutes, or critical immediately"
        case .diskLow: return "Less than 10 GB or 10% free for 10 minutes (once a day)"
        case .chargingWarm: return "Charging while warm for 10 minutes (off by default)"
        }
    }
}

public struct AlertConfiguration: Sendable, Equatable {
    public var cpuCulprit: Bool
    public var thermalHigh: Bool
    public var memoryPressure: Bool
    public var diskLow: Bool
    public var chargingWarm: Bool

    public init(
        cpuCulprit: Bool = true,
        thermalHigh: Bool = true,
        memoryPressure: Bool = true,
        diskLow: Bool = true,
        chargingWarm: Bool = false
    ) {
        self.cpuCulprit = cpuCulprit
        self.thermalHigh = thermalHigh
        self.memoryPressure = memoryPressure
        self.diskLow = diskLow
        self.chargingWarm = chargingWarm
    }

    public func isEnabled(_ rule: AlertRule) -> Bool {
        switch rule {
        case .cpuCulprit: return cpuCulprit
        case .thermalHigh: return thermalHigh
        case .memoryPressure: return memoryPressure
        case .diskLow: return diskLow
        case .chargingWarm: return chargingWarm
        }
    }

    public mutating func setEnabled(_ rule: AlertRule, _ enabled: Bool) {
        switch rule {
        case .cpuCulprit: cpuCulprit = enabled
        case .thermalHigh: thermalHigh = enabled
        case .memoryPressure: memoryPressure = enabled
        case .diskLow: diskLow = enabled
        case .chargingWarm: chargingWarm = enabled
        }
    }
}

public struct AlertNotification: Sendable, Equatable, Identifiable {
    public let id: String
    public let rule: AlertRule
    public let title: String
    public let body: String
    public let level: StatusLevel
    public let firedAt: TimeInterval

    public init(id: String, rule: AlertRule, title: String, body: String, level: StatusLevel, firedAt: TimeInterval) {
        self.id = id
        self.rule = rule
        self.title = title
        self.body = body
        self.level = level
        self.firedAt = firedAt
    }
}

public struct AlertEvent: Sendable, Equatable, Identifiable {
    public let id: String
    public let rule: AlertRule
    public let title: String
    public let body: String
    public let level: StatusLevel
    public let firedAt: TimeInterval
    public var clearedAt: TimeInterval?

    public init(id: String, rule: AlertRule, title: String, body: String, level: StatusLevel, firedAt: TimeInterval, clearedAt: TimeInterval? = nil) {
        self.id = id
        self.rule = rule
        self.title = title
        self.body = body
        self.level = level
        self.firedAt = firedAt
        self.clearedAt = clearedAt
    }
}

public struct AlertTimings: Sendable, Equatable {
    public var cpuDwell: TimeInterval = 300
    public var cpuCooldown: TimeInterval = 1800
    public var cpuRearmAfterClear: TimeInterval = 600

    public var thermalDwell: TimeInterval = 120
    public var thermalCooldown: TimeInterval = 1800

    public var memoryWarningDwell: TimeInterval = 120
    public var memoryCooldown: TimeInterval = 1800

    public var diskDwell: TimeInterval = 600
    public var diskCooldown: TimeInterval = 86_400

    public var chargingWarmDwell: TimeInterval = 600
    public var chargingWarmCooldown: TimeInterval = 3600

    /// At most one notification in any 15-minute window across all rules.
    public var globalRateLimit: TimeInterval = 900
    public var eventRetention: TimeInterval = 86_400

    public var cpuCulpritCapacityFraction: Double = 0.85
    // Die thresholds apply to the typical CPU die temperature (hotter-half
    // mean of the die sensors). macOS thermalState serious/critical remains
    // the primary high signal.
    public var thermalHighDieFanless: Double = 100
    public var thermalHighDieFanned: Double = 104
    public var warmDieFanless: Double = 82
    public var warmDieFanned: Double = 90
    public var diskLowFreeBytes: UInt64 = 10_000_000_000
    public var diskLowFreeFraction: Double = 0.10

    public init() {}
}

/// Evaluates the five alert rules against each snapshot with dwell, cooldown,
/// hysteresis, a global rate limit and an in-memory 24 h event log.
/// Pure with respect to time: callers pass monotonic seconds, so tests drive
/// it with a synthetic clock.
public final class AlertEngine {
    private struct RuleState {
        var conditionStartedAt: TimeInterval?
        var firedThisEpisode = false
        var lastFiredAt: TimeInterval?
        /// Time the condition most recently became false while waiting to re-arm.
        var clearedConfirmedAt: TimeInterval?
        /// True when the rule may fire again (never fired, or cleared long enough).
        var rearmedAfterClear = true
    }

    private struct Candidate {
        let rule: AlertRule
        let priority: Int
        let title: String
        let body: String
        let level: StatusLevel
        let dwell: TimeInterval
        let cooldown: TimeInterval
        let rearmAfterClear: TimeInterval
        let repeatsWhileActive: Bool
    }

    public var timings: AlertTimings
    public var configuration: AlertConfiguration
    public private(set) var events: [AlertEvent] = []

    private var states: [AlertRule: RuleState] = [:]
    private var lastAnyFiredAt: TimeInterval?
    private let maxEvents = 200

    public init(configuration: AlertConfiguration = AlertConfiguration(), timings: AlertTimings = AlertTimings()) {
        self.configuration = configuration
        self.timings = timings
        for rule in AlertRule.allCases { states[rule] = RuleState() }
    }

    /// Advances all rules by one observation and returns the notification to
    /// deliver, if any. Rules still track state while `muted` is true, but no
    /// notification is fired and no event is recorded.
    public func step(
        at time: TimeInterval,
        snapshot: MetricsSnapshot,
        topCulprit: RankedCulprit?,
        heatTierCapacityPercent: Double,
        isFanless: Bool = true,
        muted: Bool = false,
        topMemoryCulprit: RankedCulprit? = nil
    ) -> AlertNotification? {
        let candidates = evaluateConditions(
            at: time,
            snapshot: snapshot,
            topCulprit: topCulprit,
            heatTierCapacityPercent: heatTierCapacityPercent,
            isFanless: isFanless,
            topMemoryCulprit: topMemoryCulprit
        )

        // Update per-rule condition tracking (dwell start, episode clear, re-arm).
        for candidate in candidates {
            var state = states[candidate.rule] ?? RuleState()
            if candidate.dwell >= 0 {
                if state.conditionStartedAt == nil { state.conditionStartedAt = time }
                // A blip back into the condition resets the "clear + N min" timer.
                if !state.rearmedAfterClear { state.clearedConfirmedAt = nil }
            } else {
                state.conditionStartedAt = nil
                if state.firedThisEpisode {
                    state.firedThisEpisode = false
                    closeOpenEvent(rule: candidate.rule, at: time)
                }
                if !state.rearmedAfterClear {
                    if state.clearedConfirmedAt == nil { state.clearedConfirmedAt = time }
                    if let cleared = state.clearedConfirmedAt, time - cleared >= candidate.rearmAfterClear {
                        state.rearmedAfterClear = true
                    }
                }
            }
            states[candidate.rule] = state
        }

        var ready: [Candidate] = []
        for candidate in candidates where candidate.dwell >= 0 {
            guard configuration.isEnabled(candidate.rule) else { continue }
            let state = states[candidate.rule] ?? RuleState()
            guard let started = state.conditionStartedAt, time - started >= candidate.dwell else { continue }
            if state.firedThisEpisode && !candidate.repeatsWhileActive { continue }
            guard state.rearmedAfterClear else { continue }
            if let lastFired = state.lastFiredAt {
                guard time - lastFired >= candidate.cooldown else { continue }
            }
            ready.append(candidate)
        }

        pruneEvents(at: time)

        guard !muted, !ready.isEmpty else { return nil }

        if let lastAnyFiredAt, time - lastAnyFiredAt < timings.globalRateLimit {
            return nil
        }
        let chosen = ready.min { $0.priority < $1.priority } ?? ready[0]

        var state = states[chosen.rule] ?? RuleState()
        // A repeat while active closes the previous event before opening a new one.
        closeOpenEvent(rule: chosen.rule, at: time)
        state.lastFiredAt = time
        state.firedThisEpisode = true
        state.clearedConfirmedAt = nil
        state.rearmedAfterClear = chosen.rearmAfterClear <= 0
        states[chosen.rule] = state
        lastAnyFiredAt = time

        let id = "\(chosen.rule.rawValue)-\(Int(time))"
        events.append(
            AlertEvent(
                id: id,
                rule: chosen.rule,
                title: chosen.title,
                body: chosen.body,
                level: chosen.level,
                firedAt: time
            )
        )
        if events.count > maxEvents {
            events.removeFirst(events.count - maxEvents)
        }
        return AlertNotification(
            id: id,
            rule: chosen.rule,
            title: chosen.title,
            body: chosen.body,
            level: chosen.level,
            firedAt: time
        )
    }

    /// Recent events, newest first (for the settings list and the Overview strip).
    public func recentEvents(limit: Int = 5) -> [AlertEvent] {
        Array(events.reversed().prefix(limit))
    }

    /// Seeds events restored from disk (kept oldest first, capped).
    public func restoreEvents(_ restored: [AlertEvent]) {
        let existingIDs = Set(events.map(\.id))
        let merged = (restored.filter { !existingIDs.contains($0.id) } + events).sorted { $0.firedAt < $1.firedAt }
        events = Array(merged.suffix(maxEvents))
    }

    // MARK: - Conditions

    /// Returns one entry per rule. `dwell >= 0` means the condition is met
    /// (with that dwell requirement); `dwell < 0` means it is not met.
    private func evaluateConditions(
        at time: TimeInterval,
        snapshot: MetricsSnapshot,
        topCulprit: RankedCulprit?,
        heatTierCapacityPercent: Double,
        isFanless: Bool,
        topMemoryCulprit: RankedCulprit?
    ) -> [Candidate] {
        let t = timings
        var result: [Candidate] = []

        // 1. Thermal high
        let thermalStateHigh = snapshot.thermal.state == .serious || snapshot.thermal.state == .critical
        let die = snapshot.thermal.temperature?.typicalDieC
        let dieThreshold = isFanless ? t.thermalHighDieFanless : t.thermalHighDieFanned
        let thermalMet = thermalStateHigh || (die.map { $0 >= dieThreshold } ?? false)
        result.append(
            Candidate(
                rule: .thermalHigh,
                priority: 0,
                title: "Your Mac is running hot",
                body: thermalBody(snapshot: snapshot, topCulprit: topCulprit, isFanless: isFanless),
                level: .high,
                dwell: thermalMet ? t.thermalDwell : -1,
                cooldown: t.thermalCooldown,
                rearmAfterClear: 0,
                repeatsWhileActive: false
            )
        )

        // 2. Memory pressure (critical fires immediately)
        let pressure = snapshot.memory.pressure
        let memoryMet = pressure != .normal
        let memoryDwell: TimeInterval = pressure == .critical ? 0 : t.memoryWarningDwell
        result.append(
            Candidate(
                rule: .memoryPressure,
                priority: 1,
                title: pressure == .critical ? "Memory pressure is critical" : "Memory pressure warning",
                body: memoryBody(snapshot: snapshot, topHolder: topMemoryCulprit),
                level: pressure == .critical ? .high : .elevated,
                dwell: memoryMet ? memoryDwell : -1,
                cooldown: t.memoryCooldown,
                rearmAfterClear: 0,
                repeatsWhileActive: false
            )
        )

        // 3. CPU culprit: sustained group CPU at 85% of heat-tier capacity
        let culpritCPU = topCulprit?.cpuPercent ?? 0
        let threshold = t.cpuCulpritCapacityFraction * heatTierCapacityPercent
        let cpuMet = topCulprit != nil && heatTierCapacityPercent > 0 && culpritCPU >= threshold
        result.append(
            Candidate(
                rule: .cpuCulprit,
                priority: 2,
                title: "\(topCulprit?.name ?? "A process") is pegging the CPU",
                body: cpuBody(topCulprit: topCulprit, heatTierCapacityPercent: heatTierCapacityPercent),
                level: .high,
                dwell: cpuMet ? t.cpuDwell : -1,
                cooldown: t.cpuCooldown,
                rearmAfterClear: t.cpuRearmAfterClear,
                repeatsWhileActive: false
            )
        )

        // 4. Disk low (repeats at most once per cooldown while still low)
        let disk = snapshot.disk
        let freeFraction = disk.totalBytes > 0 ? Double(disk.availableBytes) / Double(disk.totalBytes) : 1
        let diskMet = disk.availableBytes < t.diskLowFreeBytes || freeFraction < t.diskLowFreeFraction
        result.append(
            Candidate(
                rule: .diskLow,
                priority: 3,
                title: "Disk space is low",
                body: diskBody(disk: disk),
                level: .elevated,
                dwell: diskMet ? t.diskDwell : -1,
                cooldown: t.diskCooldown,
                rearmAfterClear: 0,
                repeatsWhileActive: true
            )
        )

        // 5. Charging + warm (off by default)
        let charging = snapshot.battery.isPresent && snapshot.battery.isCharging
        let warmDieThreshold = isFanless ? t.warmDieFanless : t.warmDieFanned
        let warm = snapshot.thermal.state != .nominal || (die.map { $0 >= warmDieThreshold } ?? false)
        let chargingWarmMet = charging && warm
        result.append(
            Candidate(
                rule: .chargingWarm,
                priority: 4,
                title: "Charging while warm",
                body: chargingWarmBody(snapshot: snapshot, isFanless: isFanless),
                level: .elevated,
                dwell: chargingWarmMet ? t.chargingWarmDwell : -1,
                cooldown: t.chargingWarmCooldown,
                rearmAfterClear: 0,
                repeatsWhileActive: false
            )
        )
        _ = time
        return result
    }

    // MARK: - Copy

    private func cpuBody(topCulprit: RankedCulprit?, heatTierCapacityPercent: Double) -> String {
        guard let culprit = topCulprit else { return "" }
        let share = heatTierCapacityPercent > 0
            ? Int((culprit.cpuPercent / heatTierCapacityPercent * 100).rounded())
            : 0
        var text = "\(culprit.name) averaged \(Formatters.cpuPercent(culprit.cpuPercent)) CPU for \(Formatters.durationShort(timings.cpuDwell)) — \(share)% of your performance cores."
        if let child = culprit.children.first {
            text += " Busiest container: \(child.name) (\(Formatters.cpuPercent(child.cpuPercent)))."
        }
        return text
    }

    private func thermalBody(snapshot: MetricsSnapshot, topCulprit: RankedCulprit?, isFanless: Bool) -> String {
        var text = "Thermal state \(snapshot.thermal.state.displayName.lowercased())"
        if let die = snapshot.thermal.temperature?.typicalDieC {
            text += String(format: ", CPU die %.0f°C", die)
        }
        text += " for \(Formatters.durationShort(timings.thermalDwell))."
        if let culprit = topCulprit, culprit.cpuPercent >= 2 {
            text += " Main load: \(culprit.name) (\(Formatters.cpuPercent(culprit.cpuPercent)))."
        }
        return text
    }

    private func memoryBody(snapshot: MetricsSnapshot, topHolder: RankedCulprit?) -> String {
        let memory = snapshot.memory
        var parts: [String] = []
        if memory.pressure == .warning {
            parts.append("Memory pressure has stayed at warning for \(Formatters.durationShort(timings.memoryWarningDwell)).")
        }
        var detail: [String] = []
        if memory.swapUsedBytes > 0 {
            detail.append("Swap \(Formatters.memoryGB(memory.swapUsedBytes)) in use")
        }
        detail.append(
            String(
                format: "%.1f of %.0f GB used",
                Formatters.memoryGBValue(memory.usedBytes),
                Formatters.memoryGBValue(memory.totalBytes)
            )
        )
        parts.append(detail.joined(separator: " · ") + ".")
        if memory.pressure == .critical {
            parts.append("Close an app or stop containers to free memory.")
        }
        if let topHolder, topHolder.memoryBytes >= 512 * 1_048_576 {
            parts.append("Biggest memory holder: \(topHolder.name) (\(Formatters.megabytes(topHolder.memoryBytes))).")
        }
        return parts.joined(separator: " ")
    }

    private func diskBody(disk: DiskSample) -> String {
        var text = "Only \(Formatters.diskGB(disk.availableBytes)) free on \(disk.mountPath)."
        if let docker = disk.dockerImageBytes {
            text += " Docker disk image: \(Formatters.diskGB(docker))."
        }
        return text
    }

    private func chargingWarmBody(snapshot: MetricsSnapshot, isFanless: Bool) -> String {
        var text = "Battery is charging and the Mac has stayed warm"
        if let die = snapshot.thermal.temperature?.typicalDieC {
            text += String(format: " (CPU die %.0f°C)", die)
        }
        text += " for \(Formatters.durationShort(timings.chargingWarmDwell)). Unplugging can reduce heat."
        return text
    }

    // MARK: - Events

    private func closeOpenEvent(rule: AlertRule, at time: TimeInterval) {
        if let index = events.lastIndex(where: { $0.rule == rule && $0.clearedAt == nil }) {
            events[index].clearedAt = time
        }
    }

    private func pruneEvents(at time: TimeInterval) {
        let cutoff = time - timings.eventRetention
        events.removeAll { event in
            if let cleared = event.clearedAt { return cleared < cutoff }
            return false
        }
    }
}
