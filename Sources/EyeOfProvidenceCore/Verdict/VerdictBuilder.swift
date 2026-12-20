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
        isFanless: Bool = true,
        topMemoryCulprit: RankedCulprit? = nil,
        dockerMemory: DockerMemorySummary? = nil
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

        // "Warm" only leads when the die is actually hot. A `fair` thermal
        // state with a cool die is routine under load, so real memory pressure
        // outranks it in the verdict.
        let die = snapshot.thermal.temperature?.typicalDieC
        let dieIsHot = (die ?? 0) >= 85

        func warmVerdict() -> Verdict {
            if let phrase = culpritPhrase() {
                var text = "Warm: \(phrase)"
                if charging { text += " · charging" }
                return Verdict(text: text, level: .elevated)
            }
            var text: String
            if let die {
                text = "Warm: \(Formatters.temperature(die))"
            } else {
                text = "Warm: thermal state \(snapshot.thermal.state.displayName.lowercased())"
            }
            if charging { text += " · charging" }
            return Verdict(text: text, level: .elevated)
        }

        // 2. Thermal elevated with a genuinely hot die
        if statuses.thermal.level == .elevated, dieIsHot {
            return warmVerdict()
        }

        // 3. Memory critical
        if statuses.memory.level == .high {
            return Verdict(
                text: memoryText(prefix: "Sluggish risk: memory pressure critical", memory: memory, holder: topMemoryCulprit, dockerMemory: dockerMemory),
                level: .high
            )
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

        // 5. Memory warning (outranks a cool-die `fair` thermal state)
        if statuses.memory.level == .elevated {
            return Verdict(
                text: memoryText(prefix: "Sluggish risk: memory pressure warning", memory: memory, holder: topMemoryCulprit, dockerMemory: dockerMemory),
                level: .elevated
            )
        }

        // 6. Thermal elevated with a cool die (routine `fair` state)
        if statuses.thermal.level == .elevated {
            return warmVerdict()
        }

        // 7. Disk tight
        if statuses.disk.level != .normal {
            var text = "Disk tight: \(Formatters.diskGB(snapshot.disk.availableBytes)) free"
            if let docker = snapshot.disk.dockerImageBytes {
                text += " · Docker image \(Formatters.diskGB(docker))"
            }
            return Verdict(text: text, level: statuses.disk.level)
        }

        // 8. All good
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

    private func memoryText(
        prefix: String,
        memory: MemorySample,
        holder: RankedCulprit?,
        dockerMemory: DockerMemorySummary?
    ) -> String {
        var text = prefix
        if memory.swapUsedBytes > 0 {
            text += " · swap \(Formatters.memoryGB(memory.swapUsedBytes))"
        }
        // Docker VM is the biggest holder: explain its reserved limit vs what
        // the containers actually use.
        if let dockerMemory, dockerMemory.limitBytes > 0,
           let holder, holder.id == DockerProcessMatcher.groupID,
           holder.memoryBytes >= 512 * 1_048_576 {
            text += " — Docker VM: \(Formatters.memoryGB(dockerMemory.limitBytes)) limit, containers use \(Formatters.memoryGB(dockerMemory.containersUsedBytes))"
            return text
        }
        // Name the biggest memory holder when it is meaningful (≥ 512 MB).
        if let holder, holder.memoryBytes >= 512 * 1_048_576 {
            text += " — biggest: \(holder.name) \(Formatters.megabytes(holder.memoryBytes))"
        }
        return text
    }
}
