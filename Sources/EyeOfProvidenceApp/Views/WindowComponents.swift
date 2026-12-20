import Charts
import EyeOfProvidenceCore
import SwiftUI

struct SeriesPoint: Identifiable, Equatable {
    let time: TimeInterval
    let date: Date
    let value: Double
    var id: TimeInterval { time }
}

@MainActor
func makeSeriesPoints(
    model: MonitorModel,
    metric: HistoryMetric,
    range: ChartRange,
    maxPoints: Int = 240
) -> [SeriesPoint] {
    let raw = model.historyValues(for: metric, range: range)
    let sampled: [TimedValue]
    if raw.count > maxPoints, maxPoints > 1 {
        // Downsample by bucket-averaging so Swift Charts never renders more
        // than ~240 marks per series (a 6 h range would otherwise be 2,160
        // marks per chart, several charts deep).
        let bucketSize = Int((Double(raw.count) / Double(maxPoints)).rounded(.up))
        var reduced: [TimedValue] = []
        reduced.reserveCapacity(maxPoints + 1)
        var index = 0
        while index < raw.count {
            let end = min(index + bucketSize, raw.count)
            var valueSum = 0.0
            var timeSum = 0.0
            for position in index..<end {
                valueSum += raw[position].value
                timeSum += raw[position].time
            }
            let count = Double(end - index)
            reduced.append(TimedValue(time: timeSum / count, value: valueSum / count))
            index = end
        }
        sampled = reduced
    } else {
        sampled = raw
    }
    return sampled.map {
        SeriesPoint(time: $0.time, date: model.date(forUptime: $0.time), value: $0.value)
    }
}

/// Rounded panel used for every dashboard card.
struct Card<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.tileFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.tileStroke, lineWidth: 0.5)
        )
    }
}

struct StatCard: View {
    let title: String
    let value: String
    var detail: String? = nil
    var level: StatusLevel = .normal

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                if level != .normal {
                    Circle()
                        .fill(Theme.statusColor(level))
                        .frame(width: 6, height: 6)
                }
            }
            Text(value)
                .font(.system(size: 22, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.tileFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.tileStroke, lineWidth: 0.5)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value)\(detail.map { ", \($0)" } ?? "")")
    }
}

/// History chart with hover crosshair and shared time selection.
struct HistoryChart: View {
    let title: String
    let unit: String
    let points: [SeriesPoint]
    let color: Color
    @Binding var selectedDate: Date?
    var area: Bool = true
    var yDomain: ClosedRange<Double>? = nil
    var integerAxisLabels: [String]? = nil
    var format: (Double) -> String = { String(format: "%.1f", $0) }
    var height: CGFloat = 150

    private var selectedPoint: SeriesPoint? {
        guard let selectedDate else { return nil }
        return points.min {
            abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if !unit.isEmpty {
                    Text("· \(unit)")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 6)
                if let selectedPoint {
                    Text("\(Self.clock.string(from: selectedPoint.date)) · \(format(selectedPoint.value))\(unit.isEmpty ? "" : " \(unit)")")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if points.count >= 2 {
                chart
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
                    .overlay(
                        Text("Collecting data for this range…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    )
                    .frame(height: height)
            }
        }
    }

    @ViewBuilder
    private var chart: some View {
        Chart {
            ForEach(points) { point in
                if area, integerAxisLabels == nil {
                    AreaMark(
                        x: .value("Time", point.date),
                        y: .value(title, point.value)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [color.opacity(0.28), color.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                LineMark(
                    x: .value("Time", point.date),
                    y: .value(title, point.value)
                )
                .interpolationMethod(integerAxisLabels == nil ? .monotone : .stepEnd)
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            }
            if let selectedDate {
                RuleMark(x: .value("Time", selectedDate))
                    .foregroundStyle(Color.secondary.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXSelection(value: $selectedDate)
        .modifier(YDomainModifier(domain: yDomain))
        .chartYAxis {
            if let labels = integerAxisLabels {
                AxisMarks(position: .leading, values: Array(0..<labels.count)) { value in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
                    AxisValueLabel {
                        if let index = value.as(Int.self), index < labels.count {
                            Text(labels[index])
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text(axisNumber(raw))
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.05))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(axisTimeFormatter.string(from: date))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(height: height)
    }

    private func axisNumber(_ value: Double) -> String {
        if abs(value) >= 100 { return String(format: "%.0f", value) }
        if abs(value) >= 10 { return String(format: "%.0f", value) }
        return String(format: "%.1f", value)
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    private static let axisTimeShort: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let axisTimeMedium: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    /// Short (h:mm) labels for long spans; second precision when the visible
    /// span is 15 minutes or less, so 5-minute charts don't repeat "4:02 AM".
    private var axisTimeFormatter: DateFormatter {
        guard let first = points.first, let last = points.last else { return Self.axisTimeShort }
        return last.date.timeIntervalSince(first.date) <= 900 ? Self.axisTimeMedium : Self.axisTimeShort
    }
}

private struct YDomainModifier: ViewModifier {
    let domain: ClosedRange<Double>?

    func body(content: Content) -> some View {
        if let domain {
            content.chartYScale(domain: domain)
        } else {
            content
        }
    }
}

/// Per-core utilization bars grouped by performance cluster.
struct CoreBarsView: View {
    struct CoreLoad: Identifiable {
        let index: Int
        let value: Double
        var id: Int { index }
    }

    struct TierSlice: Identifiable {
        let index: Int
        let name: String
        let cores: [CoreLoad]
        var id: Int { index }
    }

    let topology: ChipInfo
    let perCore: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(tierSlices) { tier in
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(tier.name.uppercased()) · \(tier.cores.count) CORES")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(.secondary)
                    ForEach(tier.cores) { core in
                        coreRow(core)
                    }
                }
            }
        }
    }

    private func coreRow(_ core: CoreLoad) -> some View {
        HStack(spacing: 8) {
            Text("C\(core.index)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Capsule()
                        .fill(barColor(core.value))
                        .frame(width: max(3, geometry.size.width * min(max(core.value / 100.0, 0), 1)))
                }
            }
            .frame(height: 8)
            Text(String(format: "%.0f%%", core.value))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .frame(width: 40, alignment: .trailing)
        }
        .frame(height: 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Core \(core.index): \(Int(core.value.rounded())) percent")
    }

    private func barColor(_ value: Double) -> Color {
        if value >= 85 { return Color(nsColor: .systemRed) }
        if value >= 50 { return Color(nsColor: .systemOrange) }
        return Color(nsColor: .secondaryLabelColor)
    }

    private var tierSlices: [TierSlice] {
        var slices: [TierSlice] = []
        var offset = 0
        for level in topology.performanceLevels {
            guard offset < perCore.count else { break }
            let end = min(offset + max(level.logicalCores, 1), perCore.count)
            let cores = (offset..<end).map { CoreLoad(index: $0, value: perCore[$0]) }
            slices.append(TierSlice(index: level.index, name: level.name, cores: cores))
            offset = end
        }
        if offset < perCore.count {
            let cores = (offset..<perCore.count).map { CoreLoad(index: $0, value: perCore[$0]) }
            slices.append(TierSlice(index: slices.count, name: "Other", cores: cores))
        }
        return slices
    }
}
