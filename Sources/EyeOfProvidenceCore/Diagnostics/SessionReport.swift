import Foundation

/// Plain-text summary of a time window from the in-memory history: min / mean /
/// max for the key metrics plus alert events that fired in the window.
public enum SessionReportBuilder {
    private struct Stats {
        var minimum = Double.infinity
        var maximum = -Double.infinity
        var sum = 0.0
        var count = 0
        mutating func add(_ value: Double) {
            minimum = min(minimum, value)
            maximum = max(maximum, value)
            sum += value
            count += 1
        }
        func line(_ label: String, _ unit: String, _ format: String = "%.1f") -> String? {
            guard count > 0 else { return nil }
            let mean = sum / Double(count)
            return String(format: "  %@: min \(format) · mean \(format) · max \(format) %@ (%d samples)", label, minimum, mean, maximum, unit, count)
        }
    }

    public static func build(
        range: ChartRange,
        history: HistoryStore,
        now: TimeInterval,
        events: [AlertEvent],
        verdict: String,
        topology: ChipInfo,
        wallet: String? = nil
    ) -> String {
        var lines: [String] = []
        lines.append("Eye of Providence · session report (\(range.title))")
        lines.append("Machine: \(topology.brandString) (\(topology.modelIdentifier)) · \(topology.physicalCores) cores · \(String(format: "%.0f", topology.memoryGiB)) GB")
        lines.append("Verdict now: \(verdict)")
        lines.append("")
        lines.append("Metrics over \(range.title)")

        func stats(_ metric: HistoryMetric) -> Stats {
            var stats = Stats()
            for value in history.chartValues(for: metric, range: range, endingAt: now) {
                stats.add(value.value)
            }
            return stats
        }

        let rows: [(HistoryMetric, String, String, String)] = [
            (.cpuTotal, "CPU total", "%", "%.1f"),
            (.heatTierLoad, "Heat tier (tier 0)", "%", "%.1f"),
            (.memoryUsedGiB, "Memory used", "GB", "%.1f"),
            (.compressedGiB, "Compressed memory", "GB", "%.1f"),
            (.swapGiB, "Swap used", "GB", "%.2f"),
            (.dieTemp, "CPU die (typical)", "°C", "%.1f"),
            (.diskFreeGB, "Disk free", "GB", "%.0f"),
            (.diskWriteMBs, "Disk write", "MB/s", "%.1f"),
            (.netRxMBs, "Network download", "MB/s", "%.2f"),
        ]
        var wroteMetric = false
        for (metric, label, unit, format) in rows {
            if let line = stats(metric).line(label, unit, format) {
                lines.append(line)
                wroteMetric = true
            }
        }
        if !wroteMetric {
            lines.append("  (no samples in memory for this range yet)")
        }

        lines.append("")
        lines.append("Alerts in this window")
        let recent = events.filter { $0.firedAt >= now - range.seconds }.sorted { $0.firedAt < $1.firedAt }
        if recent.isEmpty {
            lines.append("  (none)")
        } else {
            for event in recent {
                lines.append("  - \(event.title)\(event.clearedAt == nil ? " (ongoing)" : "") — \(event.body)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
