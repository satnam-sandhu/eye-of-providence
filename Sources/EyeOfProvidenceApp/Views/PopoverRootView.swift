import EyeOfProvidenceCore
import SwiftUI

/// The 360 pt menu bar popover: verdict line, 2×2 tiles, top consumers,
/// battery strip.
struct PopoverRootView: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let banner = model.bannerAlert {
                AlertBannerView(alert: banner) {
                    model.dismissAlertBanner()
                }
            }
            if let snapshot = model.snapshot {
                tileGrid(snapshot)
                CulpritListView(
                    culprits: model.culprits,
                    logicalCores: model.topology.logicalCores,
                    onStopContainer: { child in model.confirmAndStopContainer(id: child.id, name: child.name) },
                    onTogglePauseContainer: { child in
                        model.confirmAndSetContainerPaused(id: child.id, name: child.name, paused: !child.isPaused)
                    },
                    onQuitApp: { culprit in model.confirmAndQuitApp(culprit: culprit) }
                )
                footer(snapshot.battery)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Taking first sample…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .padding(Theme.padding)
        .frame(width: Theme.popoverWidth, alignment: .leading)
    }

    // MARK: - Header / verdict

    private var header: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Theme.statusColor(model.verdict.level))
                .frame(width: 7, height: 7)
            Text(model.verdict.text)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .truncationMode(.tail)
                .help(model.verdict.text)
            Spacer(minLength: 4)
            if model.effectivelyPaused {
                Text(model.lowPowerPaused && !model.paused ? "Low Power" : "Paused")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Button {
                model.onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Tiles

    private func tileGrid(_ snapshot: MetricsSnapshot) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: Theme.tileGutter),
                GridItem(.flexible(), spacing: Theme.tileGutter),
            ],
            spacing: Theme.tileGutter
        ) {
            cpuTile(snapshot)
            memoryTile(snapshot)
            thermalTile(snapshot)
            diskTile(snapshot)
        }
    }

    private func cpuTile(_ snapshot: MetricsSnapshot) -> some View {
        let status = model.statuses.cpu
        let cpu = snapshot.cpu
        let value = cpu.map { String(format: "%.0f%%", $0.totalPercent) } ?? "—"
        let history = model.sparklines.cpu
        let avg1m = trailingAverage(history, seconds: 60, window: 300)
        let avg5m = trailingAverage(history, seconds: 300, window: 300)
        let detail: String
        if let avg1m, let avg5m {
            detail = "1m \(Formatters.cpuPercent(avg1m)) · 5m \(Formatters.cpuPercent(avg5m))"
        } else {
            detail = cpu == nil ? "measuring…" : "heat tier \(String(format: "%.0f%%", cpu?.heatTierPercent ?? 0))"
        }
        return TileCard(
            title: "CPU",
            value: value,
            detail: detail,
            level: status.level,
            statusWord: status.word,
            sparkline: history,
            accessibilitySummary: "\(value), \(detail), \(status.word)"
        )
        .contentShape(Rectangle())
        .onTapGesture { model.onOpenDashboard?(.cpu) }
        .help("Click to open CPU in the Dashboard")
    }

    private func memoryTile(_ snapshot: MetricsSnapshot) -> some View {
        let status = model.statuses.memory
        let memory = snapshot.memory
        let pressureWord = memory.pressure.displayName
        var detail = String(
            format: "%.1f of %.0f GB",
            Formatters.memoryGBValue(memory.usedBytes),
            Formatters.memoryGBValue(memory.totalBytes)
        )
        if memory.swapUsedBytes > 0 {
            detail += " · swap \(Formatters.memoryGB(memory.swapUsedBytes))"
        }
        return TileCard(
            title: "MEMORY",
            value: pressureWord,
            detail: detail,
            level: status.level,
            statusWord: pressureWord,
            sparkline: model.sparklines.memoryUsedGiB,
            accessibilitySummary: "\(pressureWord), \(detail)"
        )
        .contentShape(Rectangle())
        .onTapGesture { model.onOpenDashboard?(.memory) }
        .help("Click to open Memory in the Dashboard")
    }

    private func thermalTile(_ snapshot: MetricsSnapshot) -> some View {
        let status = model.statuses.thermal
        let thermal = snapshot.thermal
        let stateWord = thermal.state.displayName
        let reading = thermal.temperature
        // Headline is the typical die temperature (hotter-half mean of the CPU
        // die sensors), not the single hottest diode.
        let temp = reading?.typicalDieC
        let value = temp.map { Formatters.temperature($0) } ?? stateWord
        var detailParts: [String] = []
        if temp != nil { detailParts.append(stateWord) }
        if let cpu = snapshot.cpu, let heatTier = cpu.tiers.first {
            detailParts.append("\(heatTier.name) \(String(format: "%.0f%%", heatTier.usagePercent))")
        }
        let detail = detailParts.isEmpty ? thermal.state.displayName : detailParts.joined(separator: " · ")

        let helpText: String
        if let reading, temp != nil {
            let sensorCount = reading.sensors.filter { $0.category.isCPU }.count
            var parts = [
                "CPU die temperature: mean of the hotter half of \(sensorCount) die sensors (\(reading.source))",
            ]
            if let hottest = reading.hottestDieC {
                parts.append(String(format: "hottest single sensor %.0f°", hottest))
            }
            if let average = reading.averageCPUDieC {
                parts.append(String(format: "average %.0f°", average))
            }
            parts.append("This is on-die silicon temperature, not chassis surface temperature.")
            helpText = parts.joined(separator: " · ")
        } else {
            helpText = "No die-temperature sensor answered on this Mac; showing thermal state."
        }

        return TileCard(
            title: "THERMAL",
            value: value,
            detail: detail,
            level: status.level,
            statusWord: stateWord,
            sparkline: model.sparklines.thermalC,
            accessibilitySummary: "\(value), state \(stateWord), \(detail)"
        )
        .contentShape(Rectangle())
        .onTapGesture { model.onOpenDashboard?(.powerThermal) }
        .help(helpText + " Click to open Power & Thermal in the Dashboard.")
        .accessibilityHint(temp == nil ? "No die-temperature sensor answered" : helpText)
    }

    private func diskTile(_ snapshot: MetricsSnapshot) -> some View {
        let status = model.statuses.disk
        let disk = snapshot.disk
        let value = "\(Formatters.diskGB(disk.availableBytes)) free"
        var detail = "of \(Formatters.diskGB(disk.totalBytes))"
        if let docker = disk.dockerImageBytes {
            detail += " · Docker \(Formatters.diskGB(docker))"
        }
        return TileCard(
            title: "DISK",
            value: value,
            detail: detail,
            level: status.level,
            statusWord: status.word,
            sparkline: model.sparklines.diskFreeGB,
            accessibilitySummary: "\(value), \(detail)"
        )
        .contentShape(Rectangle())
        .onTapGesture { model.onOpenDashboard?(.disk) }
        .help("Click to open Disk in the Dashboard")
    }

    /// Mean of sparkline samples inside the trailing `seconds` of a `window`-second
    /// series whose samples are equally spaced (1 Hz while the popover is open).
    private func trailingAverage(_ values: [Double], seconds: Double, window: Double) -> Double? {
        guard values.count >= 2, window > 0 else { return nil }
        let count = min(values.count, max(2, Int((Double(values.count) * seconds / window).rounded())))
        let slice = values.suffix(count)
        guard !slice.isEmpty else { return nil }
        return slice.reduce(0, +) / Double(slice.count)
    }

    // MARK: - Footer (battery strip + dashboard link)

    private func footer(_ battery: BatterySample) -> some View {
        HStack(spacing: 6) {
            if battery.isPresent, let percent = battery.percent {
                Image(systemName: battery.isCharging ? "bolt.fill" : "battery.75")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(batteryText(battery, percent: percent))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 8)
            Button {
                model.onOpenDashboard?(.overview)
            } label: {
                HStack(spacing: 3) {
                    Text("Open Dashboard")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open the dashboard window")
            .accessibilityLabel("Open Dashboard")
        }
    }

    private func batteryText(_ battery: BatterySample, percent: Double) -> String {
        let level = String(format: "Battery %.0f%%", percent)
        if battery.isCharging {
            if let watts = battery.chargingWatts {
                return "\(level) · Charging \(String(format: "%.1f W", watts))"
            }
            return "\(level) · Charging"
        }
        if battery.isOnAC == true {
            return "\(level) · On AC power"
        }
        return "\(level) · On battery"
    }
}

/// Fallback for when system notifications are unavailable: the alert is shown
/// at the top of the popover while the menu bar dot turns amber.
struct AlertBannerView: View {
    let alert: AlertNotification
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.statusColor(alert.level))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title)
                    .font(.system(size: 12, weight: .semibold))
                Text(alert.body)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss alert")
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.statusColor(alert.level).opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.statusColor(alert.level).opacity(0.25), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}
