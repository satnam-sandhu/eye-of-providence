import Foundation

public struct Verdict: Sendable, Equatable {
    public let text: String
    public let level: StatusLevel

    public init(text: String, level: StatusLevel) {
        self.text = text
        self.level = level
    }
}

/// Builds the one-sentence popover header from a snapshot, stable statuses and
/// the top culprit. Deterministic templates, worst condition first.
public final class VerdictBuilder {
    private var quietSince: TimeInterval?
    private var dominantCulpritID: String?
    private var dominantSince: TimeInterval = 0

    public init() {}

    public func make(
        at time: TimeInterval,
        snapshot: MetricsSnapshot,
        statuses: StatusSet,
        heatTierPercent: Double,
        topCulprit: RankedCulprit?,
        isFanless: Bool = true
    ) -> Verdict {
        // Only a culprit at or above 2% sustained CPU is worth naming.
        let culprit = topCulprit.flatMap { $0.cpuPercent >= 2.0 ? $0 : nil }
        let charging = snapshot.battery.isPresent && snapshot.battery.isCharging
        let memory = snapshot.memory

        func culpritPhrase() -> String? {
            guard let culprit else { return nil }
            let cpu = Formatters.cpuPercent(culprit.cpuPercent)
            if dominantCulpritID == culprit.id {
                let duration = time - dominantSince
                if duration >= 60 {
                    return "\(culprit.name) \(cpu) for \(Formatters.durationShort(duration))"
                }
                return "\(culprit.name) \(cpu)"
            }
            dominantCulpritID = culprit.id
            dominantSince = time
            return "\(culprit.name) \(cpu)"
        }

        // 1. Thermal high
        if statuses.thermal.level == .high {
            var parts = ["Hot:"]
            if let die = snapshot.thermal.temperature?.typicalDieC {
                parts.append(Formatters.temperature(die))
            } else {
                parts.append(snapshot.thermal.state.displayName.lowercased())
            }
            if let phrase = culpritPhrase() {
                parts.append("· \(phrase)")
            }
            if charging {
                parts.append("· charging")
            }
            return Verdict(text: parts.joined(separator: " "), level: .high)
        }

        // 2. Thermal elevated (warm)
        if statuses.thermal.level == .elevated {
            if let phrase = culpritPhrase() {
                var text = "Warm: \(phrase)"
                if charging { text += " · charging" }
                return Verdict(text: text, level: .elevated)
            }
            var text: String
            if let die = snapshot.thermal.temperature?.typicalDieC {
                text = "Warm: \(Formatters.temperature(die))"
            } else {
                text = "Warm: thermal state \(snapshot.thermal.state.displayName.lowercased())"
            }
            if charging { text += " · charging" }
            return Verdict(text: text, level: .elevated)
        }

        // 3. Memory critical
        if statuses.memory.level == .high {
            return Verdict(text: memoryText(prefix: "Sluggish risk: memory pressure critical", memory: memory), level: .high)
        }

        // 4. Sustained CPU on the heat tier without thermal elevation
        if statuses.cpu.level == .high {
            if let phrase = culpritPhrase() {
                return Verdict(text: "Heavy load: \(phrase)", level: .high)
            }
            return Verdict(
                text: String(format: "Heavy load: performance tier at %.0f%%", heatTierPercent),
                level: .high
            )
        }

        // 5. Memory warning
        if statuses.memory.level == .elevated {
            return Verdict(text: memoryText(prefix: "Sluggish risk: memory pressure warning", memory: memory), level: .elevated)
        }

        // 6. Disk tight
        if statuses.disk.level != .normal {
            var text = "Disk tight: \(Formatters.diskGB(snapshot.disk.availableBytes)) free"
            if let docker = snapshot.disk.dockerImageBytes {
                text += " · Docker image \(Formatters.diskGB(docker))"
            }
            return Verdict(text: text, level: statuses.disk.level)
        }

        // 7. All good
        dominantCulpritID = nil
        if let culprit {
            quietSince = nil
            return Verdict(
                text: "All good · top consumer is \(culprit.name) at \(Formatters.cpuPercent(culprit.cpuPercent))",
                level: .normal
            )
        }
        if quietSince == nil { quietSince = time }
        let quietSeconds = max(0, time - (quietSince ?? time))
        if quietSeconds >= 1 {
            return Verdict(text: "All good · quiet for \(Formatters.durationShort(quietSeconds))", level: .normal)
        }
        return Verdict(text: "All good", level: .normal)
    }

    private func memoryText(prefix: String, memory: MemorySample) -> String {
        var text = prefix
        if memory.swapUsedBytes > 0 {
            text += " · swap \(Formatters.memoryGB(memory.swapUsedBytes))"
        }
        return text
    }
}
