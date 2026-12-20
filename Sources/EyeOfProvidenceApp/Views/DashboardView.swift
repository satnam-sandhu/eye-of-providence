import AppKit
import EyeOfProvidenceCore
import SwiftUI

enum DashboardSection: String, CaseIterable, Identifiable {
    case overview
    case cpu
    case memory
    case disk
    case network
    case powerThermal
    case processes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .disk: return "Disk"
        case .network: return "Network"
        case .powerThermal: return "Power & Thermal"
        case .processes: return "Processes"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "network"
        case .powerThermal: return "thermometer.medium"
        case .processes: return "list.bullet.rectangle"
        }
    }
}

struct DashboardView: View {
    @ObservedObject var model: MonitorModel
    @State private var section: DashboardSection?
    @State private var range: ChartRange = .fiveMinutes
    @State private var hoverDate: Date?

    init(model: MonitorModel, initialSection: DashboardSection = .overview) {
        _model = ObservedObject(wrappedValue: model)
        _section = State(initialValue: initialSection)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                ForEach(DashboardSection.allCases) { item in
                    Label(item.title, systemImage: item.icon)
                        .tag(item)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 184, max: 230)
        } detail: {
            DashboardDetail(model: model, section: section ?? .overview, range: $range, hoverDate: $hoverDate)
                .frame(minWidth: 720, minHeight: 520)
        }
        .frame(minWidth: 900, minHeight: 620)
        .onChange(of: range) { _, _ in
            hoverDate = nil
        }
    }
}

/// Section header + scrollable detail. Kept separate from `NavigationSplitView`
/// so it can also be rendered off-screen for UI verification.
struct DashboardDetail: View {
    @ObservedObject var model: MonitorModel
    let section: DashboardSection
    @Binding var range: ChartRange
    @Binding var hoverDate: Date?
    var scrollable: Bool = true
    /// Replaces the AppKit segmented picker with a static SwiftUI copy so
    /// off-screen renders (ImageRenderer) look the same as the real window.
    var isStaticRender: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if scrollable {
                ScrollView {
                    sectionContent
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                sectionContent
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(section.title)
                .font(.system(size: 20, weight: .semibold))
            if model.effectivelyPaused {
                Text("Paused")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isStaticRender {
                HStack(spacing: 3) {
                    ForEach(ChartRange.allCases) { item in
                        Text(item.title)
                            .font(.system(size: 11, weight: item == range ? .semibold : .regular))
                            .foregroundStyle(item == range ? Color.primary : Color.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(item == range ? Color.primary.opacity(0.12) : Color.clear)
                            )
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
            } else {
                Picker("Range", selection: $range) {
                    ForEach(ChartRange.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 230)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch section {
        case .overview:
            OverviewSection(model: model)
        case .cpu:
            CPUSection(model: model, range: range, hoverDate: $hoverDate)
        case .memory:
            MemorySection(model: model, range: range, hoverDate: $hoverDate)
        case .disk:
            DiskSection(model: model, range: range, hoverDate: $hoverDate)
        case .network:
            NetworkSection(model: model, range: range, hoverDate: $hoverDate)
        case .powerThermal:
            PowerThermalSection(model: model, range: range, hoverDate: $hoverDate)
        case .processes:
            ProcessesSection(model: model)
        }
    }
}

// MARK: - Processes explorer

private struct ProcessesSection: View {
    enum SortKey: String, CaseIterable, Identifiable {
        case cpu = "CPU"
        case memory = "Memory"
        case disk = "Disk"
        case name = "Name"
        var id: String { rawValue }
    }

    struct GroupRow: Identifiable {
        let id: String
        let name: String
        let count: Int
        let cpu: Double
        let memory: UInt64
        let read: Double
        let write: Double
        let bundlePath: String?
    }

    @ObservedObject var model: MonitorModel
    @State private var query = ""
    @State private var sort: SortKey = .cpu
    @State private var groupByApp = false

    private var groupRows: [GroupRow] {
        let all = model.snapshot?.processes ?? []
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        struct Agg { var cpu = 0.0; var memory: UInt64 = 0; var read = 0.0; var write = 0.0; var count = 0; var name: String; var path: String? }
        var groups: [String: Agg] = [:]
        for process in all {
            let identity = model.processIdentities[process.pid] ?? ProcessIdentity.fallback(name: process.name)
            var agg = groups[identity.groupID] ?? Agg(name: identity.displayName, path: identity.bundlePath)
            agg.cpu += process.cpuPercent
            agg.memory &+= process.residentBytes
            agg.read += process.diskReadBytesPerSecond
            agg.write += process.diskWriteBytesPerSecond
            agg.count += 1
            agg.path = identity.bundlePath ?? agg.path
            groups[identity.groupID] = agg
        }
        var rows = groups.map { GroupRow(id: $0.key, name: $0.value.name, count: $0.value.count, cpu: $0.value.cpu, memory: $0.value.memory, read: $0.value.read, write: $0.value.write, bundlePath: $0.value.path) }
        if !trimmed.isEmpty {
            rows = rows.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        }
        switch sort {
        case .cpu: rows.sort { $0.cpu > $1.cpu }
        case .memory: rows.sort { $0.memory > $1.memory }
        case .disk: rows.sort { ($0.read + $0.write) > ($1.read + $1.write) }
        case .name: rows.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        return Array(rows.prefix(150))
    }

    private var rows: [ProcessSample] {
        let all = model.snapshot?.processes ?? []
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let filtered = trimmed.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        let sorted: [ProcessSample]
        switch sort {
        case .cpu: sorted = filtered.sorted { $0.cpuPercent > $1.cpuPercent }
        case .memory: sorted = filtered.sorted { $0.residentBytes > $1.residentBytes }
        case .disk: sorted = filtered.sorted { ($0.diskReadBytesPerSecond + $0.diskWriteBytesPerSecond) > ($1.diskReadBytesPerSecond + $1.diskWriteBytesPerSecond) }
        case .name: sorted = filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        return Array(sorted.prefix(150))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                TextField("Search processes…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                Toggle("Group by app", isOn: $groupByApp)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                Spacer()
                Picker("Sort", selection: $sort) {
                    ForEach(SortKey.allCases) { key in Text(key.rawValue).tag(key) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
            }
            Card(title: "Processes · \(groupByApp ? groupRows.count : rows.count) shown · sampled every 5 s (1 s with popover open)") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("NAME").frame(maxWidth: .infinity, alignment: .leading)
                        Text(groupByApp ? "PROCS" : "PID").frame(width: 56, alignment: .trailing)
                        Text("CPU").frame(width: 62, alignment: .trailing)
                        if !groupByApp {
                            Text("AVG 1M").frame(width: 58, alignment: .trailing)
                            Text("AVG 5M").frame(width: 58, alignment: .trailing)
                        }
                        Text("MEMORY").frame(width: 80, alignment: .trailing)
                        Text("DISK R/W").frame(width: 132, alignment: .trailing)
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    Divider()
                    if groupByApp {
                        if groupRows.isEmpty {
                            Text(query.isEmpty ? "Waiting for process samples…" : "No apps match “\(query)”.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(groupRows) { group in
                                HStack(spacing: 8) {
                                    Image(nsImage: IconProvider.shared.icon(for: RankedCulprit(id: group.id, name: group.name, bundlePath: group.bundlePath, cpuPercent: group.cpu, memoryBytes: group.memory, processCount: group.count)))
                                        .resizable()
                                        .interpolation(.high)
                                        .frame(width: 14, height: 14)
                                    Text(group.name)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text("\(group.count)")
                                        .frame(width: 56, alignment: .trailing)
                                        .foregroundStyle(.tertiary)
                                    Text(Formatters.cpuPercent(group.cpu))
                                        .frame(width: 62, alignment: .trailing)
                                        .foregroundStyle(group.cpu >= 50 ? Theme.statusColor(.elevated) : .primary)
                                    Text(Formatters.megabytes(group.memory))
                                        .frame(width: 80, alignment: .trailing)
                                    Text("\(Self.rate(group.read)) / \(Self.rate(group.write))")
                                        .frame(width: 132, alignment: .trailing)
                                        .foregroundStyle(.secondary)
                                }
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .frame(height: 20)
                            }
                        }
                    } else if rows.isEmpty {
                        Text(query.isEmpty ? "Waiting for process samples…" : "No processes match “\(query)”.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(rows, id: \.pid) { process in
                            HStack(spacing: 8) {
                                Text(process.name)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(process.pid)")
                                    .frame(width: 56, alignment: .trailing)
                                    .foregroundStyle(.tertiary)
                                Text(Formatters.cpuPercent(process.cpuPercent))
                                    .frame(width: 62, alignment: .trailing)
                                    .foregroundStyle(process.cpuPercent >= 50 ? Theme.statusColor(.elevated) : .primary)
                                let average = model.processAverages[process.pid]
                                Text(average.map { Formatters.cpuPercent($0.oneMinute) } ?? "—")
                                    .frame(width: 58, alignment: .trailing)
                                    .foregroundStyle(.secondary)
                                Text(average.map { Formatters.cpuPercent($0.fiveMinute) } ?? "—")
                                    .frame(width: 58, alignment: .trailing)
                                    .foregroundStyle(.secondary)
                                Text(Formatters.megabytes(process.residentBytes))
                                    .frame(width: 80, alignment: .trailing)
                                Text("\(Self.rate(process.diskReadBytesPerSecond)) / \(Self.rate(process.diskWriteBytesPerSecond))")
                                    .frame(width: 132, alignment: .trailing)
                                    .foregroundStyle(.secondary)
                            }
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .frame(height: 20)
                        }
                    }
                }
            }
            Text("CPU uses 100% = one fully busy core; AVG 1M / AVG 5M are rolling averages of that process's CPU over the last 1 / 5 minutes (shown in process mode; collected while the app runs); memory is physical footprint (Activity Monitor style); disk R/W is current per-process throughput. Top 150 matching processes are shown.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1_000_000 { return String(format: "%.1fM", bytesPerSecond / 1_000_000.0) }
        if bytesPerSecond >= 1_000 { return String(format: "%.0fK", bytesPerSecond / 1_000.0) }
        return "0"
    }
}

// MARK: - Overview

private struct OverviewSection: View {
    @ObservedObject var model: MonitorModel

    private let tileColumns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            verdictCard
            if let snapshot = model.snapshot {
                LazyVGrid(columns: tileColumns, spacing: 12) {
                    overviewTiles(snapshot)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                Card(title: "Recent events · 24 h") {
                    EventsListView(model: model)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                Card {
                    CulpritListView(
                        culprits: model.culprits,
                        logicalCores: model.topology.logicalCores,
                        onStopContainer: { child in model.confirmAndStopContainer(id: child.id, name: child.name) },
                        onTogglePauseContainer: { child in
                            model.confirmAndSetContainerPaused(id: child.id, name: child.name, paused: !child.isPaused)
                        },
                        onQuitApp: { culprit in model.confirmAndQuitApp(culprit: culprit) }
                    )
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private var verdictCard: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Theme.statusColor(model.verdict.level))
                .frame(width: 10, height: 10)
            Text(model.verdict.text)
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.statusColor(model.verdict.level).opacity(model.verdict.level == .normal ? 0.06 : 0.13))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.tileStroke, lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func overviewTiles(_ snapshot: MetricsSnapshot) -> some View {
        let cpu = snapshot.cpu
        TileCard(
            title: "CPU",
            value: cpu.map { String(format: "%.0f%%", $0.totalPercent) } ?? "—",
            detail: "heat tier \(cpu?.tiers.first.map { "\($0.name) \(String(format: "%.0f%%", $0.usagePercent))" } ?? "—")",
            level: model.statuses.cpu.level,
            statusWord: model.statuses.cpu.word,
            sparkline: model.sparklines.cpu,
            accessibilitySummary: "CPU \(cpu.map { String(format: "%.0f%%", $0.totalPercent) } ?? "unavailable")"
        )

        let memory = snapshot.memory
        let memoryDetail = String(
            format: "%.1f of %.0f GB",
            Formatters.memoryGBValue(memory.usedBytes),
            Formatters.memoryGBValue(memory.totalBytes)
        ) + (memory.swapUsedBytes > 0 ? " · swap \(Formatters.memoryGB(memory.swapUsedBytes))" : "")
        TileCard(
            title: "MEMORY",
            value: memory.pressure.displayName,
            detail: memoryDetail,
            level: model.statuses.memory.level,
            statusWord: memory.pressure.displayName,
            sparkline: model.sparklines.memoryUsedGiB,
            accessibilitySummary: "\(memory.pressure.displayName), \(memoryDetail)"
        )

        let thermal = snapshot.thermal
        let temp = thermal.temperature?.typicalDieC
        let thermalValue = temp.map { Formatters.temperature($0) } ?? thermal.state.displayName
        TileCard(
            title: "THERMAL",
            value: thermalValue,
            detail: "\(thermal.state.displayName)\(cpu?.tiers.first.map { " · \($0.name) \(String(format: "%.0f%%", $0.usagePercent))" } ?? "")",
            level: model.statuses.thermal.level,
            statusWord: thermal.state.displayName,
            sparkline: model.sparklines.thermalC,
            accessibilitySummary: "\(thermalValue), state \(thermal.state.displayName)"
        )

        let disk = snapshot.disk
        let diskDetail = "of \(Formatters.diskGB(disk.totalBytes))"
            + (disk.dockerImageBytes.map { " · Docker \(Formatters.diskGB($0))" } ?? "")
        TileCard(
            title: "DISK",
            value: "\(Formatters.diskGB(disk.availableBytes)) free",
            detail: diskDetail,
            level: model.statuses.disk.level,
            statusWord: model.statuses.disk.word,
            sparkline: model.sparklines.diskFreeGB,
            accessibilitySummary: "\(Formatters.diskGB(disk.availableBytes)) free, \(diskDetail)"
        )
    }
}

private struct EventsListView: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        if model.events.isEmpty {
            Text("No alerts in the last 24 hours. Alerts fire only for sustained conditions.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(model.events) { event in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Theme.statusColor(event.level))
                            .frame(width: 6, height: 6)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(model.clockString(forUptime: event.firedAt))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(event.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(event.clearedAt.map { "cleared \(model.clockString(forUptime: $0))" } ?? "ongoing")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Text(event.body)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - CPU

private struct CPUSection: View {
    @ObservedObject var model: MonitorModel
    let range: ChartRange
    @Binding var hoverDate: Date?

    var body: some View {
        let snapshot = model.snapshot
        let cpu = snapshot?.cpu
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: threeColumns, spacing: 12) {
                StatCard(
                    title: "Total CPU",
                    value: cpu.map { String(format: "%.0f%%", $0.totalPercent) } ?? "—",
                    detail: "normalized across all cores (Activity Monitor style)",
                    level: model.statuses.cpu.level
                )
                StatCard(
                    title: "Heat tier",
                    value: cpu?.tiers.first.map { String(format: "%.0f%%", $0.usagePercent) } ?? "—",
                    detail: cpu?.tiers.first.map { "\($0.name) ×\($0.logicalCores) · sustained saturation heats the Mac" } ?? "",
                    level: model.statuses.cpu.level
                )
                StatCard(
                    title: "Load average",
                    value: cpu.map { String(format: "%.2f", $0.loadAverage.one) } ?? "—",
                    detail: cpu.map { String(format: "5m %.2f · 15m %.2f", $0.loadAverage.five, $0.loadAverage.fifteen) } ?? ""
                )
            }

            LazyVGrid(columns: twoColumns, spacing: 14) {
                Card {
                    HistoryChart(
                        title: "Total CPU",
                        unit: "%",
                        points: makeSeriesPoints(model: model, metric: .cpuTotal, range: range),
                        color: Color(nsColor: .systemBlue),
                        selectedDate: $hoverDate
                    )
                }
                Card {
                    HistoryChart(
                        title: "Heat tier load",
                        unit: "%",
                        points: makeSeriesPoints(model: model, metric: .heatTierLoad, range: range),
                        color: Color(nsColor: .systemOrange),
                        selectedDate: $hoverDate
                    )
                }
            }

            Card(title: "Cores by cluster") {
                if let cpu {
                    CoreBarsView(topology: model.topology, perCore: cpu.perCorePercent)
                } else {
                    Text("Waiting for the first CPU sample…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Card {
                CulpritListView(
                    culprits: model.culprits,
                    logicalCores: model.topology.logicalCores,
                    onStopContainer: { child in model.confirmAndStopContainer(id: child.id, name: child.name) },
                    onTogglePauseContainer: { child in
                        model.confirmAndSetContainerPaused(id: child.id, name: child.name, paused: !child.isPaused)
                    },
                    onQuitApp: { culprit in model.confirmAndQuitApp(culprit: culprit) }
                )
            }
        }
    }
}

// MARK: - Memory

private struct MemorySection: View {
    @ObservedObject var model: MonitorModel
    let range: ChartRange
    @Binding var hoverDate: Date?

    var body: some View {
        let memory = model.snapshot?.memory
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: fourColumns, spacing: 12) {
                StatCard(
                    title: "Pressure",
                    value: memory?.pressure.displayName ?? "—",
                    detail: memory?.pressureRawValue.map { "kernel level \($0)" } ?? "",
                    level: model.statuses.memory.level
                )
                StatCard(
                    title: "Used",
                    value: memory.map {
                        String(format: "%.1f of %.0f GB", Formatters.memoryGBValue($0.usedBytes), Formatters.memoryGBValue($0.totalBytes))
                    } ?? "—",
                    detail: memory.map { "App \(Formatters.memoryGB($0.appBytes)) · Wired \(Formatters.memoryGB($0.wiredBytes))" } ?? ""
                )
                StatCard(
                    title: "Compressed",
                    value: memory.map { Formatters.memoryGB($0.compressedBytes) } ?? "—",
                    detail: memory.map { "Cached \(Formatters.memoryGB($0.cachedBytes)) · Free \(Formatters.memoryGB($0.freeBytes))" } ?? ""
                )
                StatCard(
                    title: "Swap",
                    value: memory.map { Formatters.memoryGB($0.swapUsedBytes) } ?? "—",
                    detail: memory.map { "of \(Formatters.memoryGB($0.swapTotalBytes)) swap file" } ?? ""
                )
            }

            LazyVGrid(columns: twoColumns, spacing: 14) {
                Card {
                    HistoryChart(
                        title: "Memory used",
                        unit: "GB",
                        points: makeSeriesPoints(model: model, metric: .memoryUsedGiB, range: range),
                        color: Color(nsColor: .systemTeal),
                        selectedDate: $hoverDate
                    )
                }
                Card {
                    HistoryChart(
                        title: "Swap used",
                        unit: "GB",
                        points: makeSeriesPoints(model: model, metric: .swapGiB, range: range),
                        color: Color(nsColor: .systemPurple),
                        selectedDate: $hoverDate
                    )
                }
                Card {
                    HistoryChart(
                        title: "Compressed memory",
                        unit: "GB",
                        points: makeSeriesPoints(model: model, metric: .compressedGiB, range: range),
                        color: Color(nsColor: .systemIndigo),
                        selectedDate: $hoverDate
                    )
                }
                Card {
                    HistoryChart(
                        title: "Memory pressure",
                        unit: "",
                        points: makeSeriesPoints(model: model, metric: .memoryPressure, range: range),
                        color: Color(nsColor: .systemOrange),
                        selectedDate: $hoverDate,
                        area: false,
                        yDomain: 0...2,
                        integerAxisLabels: ["Normal", "Warning", "Critical"],
                        format: { value in
                            let labels = ["Normal", "Warning", "Critical"]
                            return labels[min(max(Int(value.rounded()), 0), 2)]
                        }
                    )
                }
            }

            Card(title: "Memory leaders · physical footprint") {
                if model.memoryLeaders.isEmpty {
                    Text("Waiting for process samples…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.memoryLeaders) { leader in
                            HStack(spacing: 8) {
                                Image(nsImage: IconProvider.shared.icon(for: leader))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 16, height: 16)
                                Text(leader.name)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if leader.processCount > 1 {
                                    Text("\(leader.processCount) procs")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer(minLength: 6)
                                Text(Formatters.cpuPercent(leader.cpuPercent))
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 48, alignment: .trailing)
                                Text(Formatters.megabytes(leader.memoryBytes))
                                    .font(.system(size: 12, weight: .medium))
                                    .monospacedDigit()
                                    .frame(minWidth: 70, alignment: .trailing)
                            }
                        }
                        Text("Physical footprint (private + compressed + IOKit), the memory figure Activity Monitor shows — not RSS. Docker's VM footprint includes its reserved guest RAM; container rows inside it show in-VM usage.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let docker = model.dockerMemorySummary {
                DockerMemoryCard(
                    summary: docker,
                    vmFootprintBytes: model.memoryLeaders.first { $0.id == DockerProcessMatcher.groupID }?.memoryBytes
                )
            }
        }
    }
}

/// Docker VM memory insight: reserved limit vs what containers actually use.
private struct DockerMemoryCard: View {
    let summary: DockerMemorySummary
    let vmFootprintBytes: UInt64?

    var body: some View {
        let underused = summary.limitBytes > 0 && summary.containersUsedBytes * 2 < summary.limitBytes
        Card(title: "Docker VM · memory") {
            VStack(alignment: .leading, spacing: 7) {
                row("VM footprint on macOS", value: vmFootprintBytes.map { Formatters.megabytes($0) } ?? "—", emphasised: true)
                row("Reserved VM memory limit", value: Formatters.memoryGB(summary.limitBytes))
                row("Used by containers inside the VM", value: Formatters.memoryGB(summary.containersUsedBytes))
                if underused {
                    Text("Containers use less than half of the VM's reserved memory. Lowering Docker Desktop → Settings → Resources → Memory would return RAM to macOS and reduce compression/swap.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func row(_ title: String, value: String, emphasised: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(emphasised ? .primary : .secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: emphasised ? .semibold : .regular))
                .monospacedDigit()
        }
    }
}

// MARK: - Disk

private struct DiskSection: View {
    @ObservedObject var model: MonitorModel
    let range: ChartRange
    @Binding var hoverDate: Date?

    var body: some View {
        let disk = model.snapshot?.disk
        VStack(alignment: .leading, spacing: 16) {
            if let disk {
                capacityCard(disk)
            }
            LazyVGrid(columns: threeColumns, spacing: 12) {
                StatCard(
                    title: "Available",
                    value: disk.map { Formatters.diskGB($0.availableBytes) } ?? "—",
                    detail: disk.map { d in
                        String(format: "%.0f%% of %@ · includes purgeable", d.totalBytes > 0 ? Double(d.availableBytes) / Double(d.totalBytes) * 100 : 0, Formatters.diskGB(d.totalBytes))
                    } ?? "",
                    level: model.statuses.disk.level
                )
                StatCard(
                    title: "Strict free",
                    value: disk.map { Formatters.diskGB($0.strictFreeBytes) } ?? "—",
                    detail: "reported directly by the volume"
                )
                StatCard(
                    title: "Docker image",
                    value: disk?.dockerImageBytes.map { Formatters.diskGB($0) } ?? "—",
                    detail: disk?.dockerImageBytes == nil ? "Docker Desktop disk image not found" : "allocated on APFS (sparse file)"
                )
            }

            LazyVGrid(columns: twoColumns, spacing: 14) {
                Card {
                    HistoryChart(
                        title: "Free space",
                        unit: "GB",
                        points: makeSeriesPoints(model: model, metric: .diskFreeGB, range: range),
                        color: Color(nsColor: .systemIndigo),
                        selectedDate: $hoverDate,
                        format: { String(format: "%.0f", $0) }
                    )
                }
                Card {
                    HistoryChart(
                        title: "Docker disk image",
                        unit: "GB",
                        points: makeSeriesPoints(model: model, metric: .dockerImageGB, range: range),
                        color: Color(nsColor: .systemOrange),
                        selectedDate: $hoverDate,
                        format: { String(format: "%.1f", $0) }
                    )
                }
                Card {
                    HistoryChart(
                        title: "Disk read throughput",
                        unit: "MB/s",
                        points: makeSeriesPoints(model: model, metric: .diskReadMBs, range: range),
                        color: Color(nsColor: .systemTeal),
                        selectedDate: $hoverDate,
                        format: { String(format: "%.1f", $0) }
                    )
                }
                Card {
                    HistoryChart(
                        title: "Disk write throughput",
                        unit: "MB/s",
                        points: makeSeriesPoints(model: model, metric: .diskWriteMBs, range: range),
                        color: Color(nsColor: .systemPink),
                        selectedDate: $hoverDate,
                        format: { String(format: "%.1f", $0) }
                    )
                }
            }

            Card(title: "Top disk writers · current rate") {
                if model.diskWriters.isEmpty {
                    Text("No significant process disk I/O right now (threshold 0.1 MB/s).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.diskWriters, id: \.pid) { process in
                            HStack(spacing: 8) {
                                Image(systemName: "internaldrive")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14)
                                Text(process.name)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 6)
                                Text("R \(Self.rate(process.diskReadBytesPerSecond))")
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 92, alignment: .trailing)
                                Text("W \(Self.rate(process.diskWriteBytesPerSecond))")
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 92, alignment: .trailing)
                            }
                        }
                        Text("Read/write throughput from proc_pid_rusage deltas for each process; un-attributed kernel/cache flushes appear only in the host throughput charts above.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Text("Docker Desktop's disk image is sparse — its apparent size can equal the whole disk. The values above are the bytes it actually occupies on APFS.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1_000_000 { return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000.0) }
        if bytesPerSecond >= 1_000 { return String(format: "%.0f KB/s", bytesPerSecond / 1_000.0) }
        return String(format: "%.0f B/s", bytesPerSecond)
    }

    private func capacityCard(_ disk: DiskSample) -> some View {
        let fraction = disk.totalBytes > 0 ? min(max(Double(disk.availableBytes) / Double(disk.totalBytes), 0), 1) : 0
        return Card(title: "Capacity") {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Theme.statusColor(model.statuses.disk.level == .normal ? .normal : model.statuses.disk.level).opacity(model.statuses.disk.level == .normal ? 0.45 : 0.85))
                            .frame(width: max(4, geometry.size.width * fraction))
                    }
                }
                .frame(height: 10)
                HStack {
                    Text("\(Formatters.diskGB(disk.availableBytes)) free of \(Formatters.diskGB(disk.totalBytes))")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                    Spacer()
                    Text("\(Formatters.diskGB(max(disk.totalBytes, disk.availableBytes) - disk.availableBytes)) used · \(Int((fraction * 100).rounded()))% free")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Network

private struct NetworkSection: View {
    @ObservedObject var model: MonitorModel
    let range: ChartRange
    @Binding var hoverDate: Date?

    var body: some View {
        let network = model.snapshot?.network
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: threeColumns, spacing: 12) {
                StatCard(
                    title: "Download",
                    value: network.map { Self.rate($0.receivedBytesPerSecond) } ?? "—",
                    detail: network.map { "total \(Formatters.diskGB($0.totalReceivedBytes)) since boot" } ?? "measuring…"
                )
                StatCard(
                    title: "Upload",
                    value: network.map { Self.rate($0.sentBytesPerSecond) } ?? "—",
                    detail: network.map { "total \(Formatters.diskGB($0.totalSentBytes)) since boot" } ?? "measuring…"
                )
                StatCard(
                    title: "Scope",
                    value: "All interfaces",
                    detail: "up, non-loopback (en*, utun*, bridge*)"
                )
            }

            LazyVGrid(columns: twoColumns, spacing: 14) {
                Card {
                    HistoryChart(
                        title: "Download",
                        unit: "MB/s",
                        points: makeSeriesPoints(model: model, metric: .netRxMBs, range: range),
                        color: Color(nsColor: .systemBlue),
                        selectedDate: $hoverDate,
                        format: { String(format: "%.2f", $0) }
                    )
                }
                Card {
                    HistoryChart(
                        title: "Upload",
                        unit: "MB/s",
                        points: makeSeriesPoints(model: model, metric: .netTxMBs, range: range),
                        color: Color(nsColor: .systemGreen),
                        selectedDate: $hoverDate,
                        format: { String(format: "%.2f", $0) }
                    )
                }
            }

            Card(title: "Containers · cumulative network I/O") {
                let rows = model.containerNetworkRows()
                if rows.isEmpty {
                    Text("No container network data. Docker may not be running, or containers are hidden in Settings → Docker.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(rows) { row in
                            HStack(spacing: 8) {
                                Image(systemName: "shippingbox")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14)
                                Text(row.name)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Text("↓ \(Formatters.megabytes(row.rxBytes))")
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 86, alignment: .trailing)
                                Text("↑ \(Formatters.megabytes(row.txBytes))")
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 86, alignment: .trailing)
                            }
                        }
                        Text("Counters are cumulative since each container started; stats stream only while the popover is open, so values refresh then.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1_000_000 {
            return String(format: "%.2f MB/s", bytesPerSecond / 1_000_000.0)
        }
        return String(format: "%.0f KB/s", bytesPerSecond / 1_000.0)
    }
}

// MARK: - Power & Thermal

private struct PowerThermalSection: View {
    @ObservedObject var model: MonitorModel
    let range: ChartRange
    @Binding var hoverDate: Date?

    var body: some View {
        let snapshot = model.snapshot
        let thermal = snapshot?.thermal
        let battery = snapshot?.battery
        let temp = thermal?.temperature
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: threeColumns, spacing: 12) {
                StatCard(
                    title: "Thermal state",
                    value: thermal?.state.displayName ?? "—",
                    detail: "macOS thermalState (primary heat signal)",
                    level: model.statuses.thermal.level
                )
                StatCard(
                    title: "CPU die · typical",
                    value: temp?.typicalDieC.map { Formatters.temperature($0) } ?? "—",
                    detail: temp.flatMap { reading in
                        reading.typicalDieC.map { typical in
                            String(format: "hotter-half mean · hottest %.0f° · %d sensors · %@", reading.hottestDieC ?? typical, reading.sensors.filter { $0.category.isCPU }.count, reading.source)
                        }
                    } ?? "No die sensor answered; using thermal state"
                )
                if let battery, battery.isPresent {
                    StatCard(
                        title: "Battery",
                        value: battery.percent.map { String(format: "%.0f%%", $0) } ?? "—",
                        detail: battery.isCharging ? "Charging" : (battery.isOnAC == true ? "On AC power" : "On battery")
                    )
                    StatCard(
                        title: "Charging power",
                        value: battery.chargingWatts.map { String(format: "%.1f W", $0) } ?? "—",
                        detail: battery.adapterWatts.map { String(format: "adapter %@ W", String(format: "%.0f", $0)) } ?? "watts into battery when charging"
                    )
                }
                StatCard(
                    title: "Low Power Mode",
                    value: model.isLowPowerMode ? "On" : "Off",
                    detail: model.lowPowerPaused ? "sampling paused" : (model.lowPowerModePauseEnabled ? "sampling pauses when enabled" : "sampling continues")
                )
                if let fans = thermal?.fanRPMs, !fans.isEmpty {
                    StatCard(
                        title: "Fans",
                        value: "\(fans.max() ?? 0) RPM",
                        detail: fans.enumerated().map { "F\($0.offset) \($0.element)" }.joined(separator: " · ")
                    )
                }
                if let gpu = snapshot?.gpu, let utilization = gpu.utilizationPercent {
                    StatCard(
                        title: "GPU",
                        value: String(format: "%.0f%%", utilization),
                        detail: gpuDetail(gpu, gpuDieC: snapshot?.thermal.temperature?.typicalGPUDieC)
                    )
                } else if let gpuDie = snapshot?.thermal.temperature?.typicalGPUDieC {
                    StatCard(
                        title: "GPU die",
                        value: Formatters.temperature(gpuDie),
                        detail: "typical GPU sensor (hotter-half mean)"
                    )
                }
                if let systemWatts = battery?.systemPowerWatts {
                    StatCard(
                        title: "System power",
                        value: String(format: "%.1f W", systemWatts),
                        detail: "SMC PSTR whole-Mac draw · per-rail CPU/GPU/ANE counters are blocked on macOS 27"
                    )
                }
            }

            LazyVGrid(columns: twoColumns, spacing: 14) {
                Card {
                    HistoryChart(
                        title: "CPU die temperature · typical",
                        unit: "°C",
                        points: makeSeriesPoints(model: model, metric: .dieTemp, range: range),
                        color: Color(nsColor: .systemOrange),
                        selectedDate: $hoverDate,
                        format: { String(format: "%.1f", $0) }
                    )
                }
                Card {
                    HistoryChart(
                        title: "Thermal state",
                        unit: "",
                        points: makeSeriesPoints(model: model, metric: .thermalState, range: range),
                        color: Color(nsColor: .systemRed),
                        selectedDate: $hoverDate,
                        area: false,
                        yDomain: 0...3,
                        integerAxisLabels: ["Nominal", "Fair", "Serious", "Critical"],
                        format: { value in
                            let labels = ["Nominal", "Fair", "Serious", "Critical"]
                            return labels[min(max(Int(value.rounded()), 0), 3)]
                        }
                    )
                }
                if battery?.isPresent == true {
                    Card {
                        HistoryChart(
                            title: "Charging power",
                            unit: "W",
                            points: makeSeriesPoints(model: model, metric: .chargingWatts, range: range),
                            color: Color(nsColor: .systemGreen),
                            selectedDate: $hoverDate,
                            format: { String(format: "%.1f", $0) }
                        )
                    }
                }
            }

            Card(title: "Heat contributors right now") {
                VStack(alignment: .leading, spacing: 6) {
                    let culprits = Array(model.culprits.prefix(3))
                    if culprits.isEmpty {
                        Text("No significant CPU consumers right now.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(culprits) { culprit in
                        HStack(spacing: 8) {
                            Image(systemName: "flame")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Theme.statusColor(model.statuses.cpu.level == .normal ? .normal : model.statuses.cpu.level))
                                .frame(width: 14)
                            Text(culprit.name)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text("\(Formatters.cpuPercent(culprit.cpuPercent)) CPU")
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let gpu = snapshot?.gpu, let utilization = gpu.utilizationPercent, utilization >= 20 {
                        HStack(spacing: 8) {
                            Image(systemName: "flame")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Theme.statusColor(.elevated))
                                .frame(width: 14)
                            Text("GPU")
                                .font(.system(size: 12))
                            Spacer(minLength: 6)
                            Text("\(Int(utilization.rounded()))% utilization")
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let battery, battery.isPresent, battery.isCharging {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color(nsColor: .systemOrange))
                                .frame(width: 14)
                            Text("Charging adds heat")
                                .font(.system(size: 12))
                            Spacer(minLength: 6)
                            Text(battery.chargingWatts.map { String(format: "%.1f W into battery", $0) } ?? "charging")
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

private func gpuDetail(_ gpu: GPUSample, gpuDieC: Double?) -> String {
    var parts: [String] = []
    if let gpuDieC { parts.append("GPU die \(Formatters.temperature(gpuDieC))") }
    if let inUse = gpu.inUseMemoryBytes { parts.append("in use \(Formatters.megabytes(inUse))") }
    if let allocated = gpu.allocatedMemoryBytes { parts.append("allocated \(Formatters.diskGB(allocated))") }
    return parts.isEmpty ? "IOAccelerator device utilization" : parts.joined(separator: " · ")
}

// MARK: - Shared grid definitions

private let twoColumns = [
    GridItem(.flexible(), spacing: 14),
    GridItem(.flexible(), spacing: 14),
]

private let threeColumns = [
    GridItem(.flexible(), spacing: 12),
    GridItem(.flexible(), spacing: 12),
    GridItem(.flexible(), spacing: 12),
]

private let fourColumns = [
    GridItem(.flexible(), spacing: 12),
    GridItem(.flexible(), spacing: 12),
    GridItem(.flexible(), spacing: 12),
    GridItem(.flexible(), spacing: 12),
]
