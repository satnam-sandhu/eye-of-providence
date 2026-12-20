import Foundation

/// Time ranges offered by the dashboard window.
public enum ChartRange: String, CaseIterable, Identifiable, Sendable {
    case fiveMinutes
    case oneHour
    case sixHours
    case twentyFourHours
    case sevenDays

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fiveMinutes: return "5m"
        case .oneHour: return "1h"
        case .sixHours: return "6h"
        case .twentyFourHours: return "24h"
        case .sevenDays: return "7d"
        }
    }

    public var seconds: TimeInterval {
        switch self {
        case .fiveMinutes: return 300
        case .oneHour: return 3600
        case .sixHours: return 21_600
        case .twentyFourHours: return 86_400
        case .sevenDays: return 604_800
        }
    }
}

/// Metrics exposed to the window charts, in display units.
public enum HistoryMetric: Sendable {
    case cpuTotal            // %
    case heatTierLoad        // %
    case memoryUsedGiB       // GiB
    case compressedGiB       // GiB
    case memoryPressure      // 0 normal, 1 warning, 2 critical
    case swapGiB             // GiB
    case dieTemp             // °C
    case thermalState        // 0 nominal … 3 critical
    case diskFreeGB          // decimal GB
    case dockerImageGB       // decimal GB
    case diskReadMBs         // decimal MB/s
    case diskWriteMBs        // decimal MB/s
    case netRxMBs            // decimal MB/s
    case netTxMBs            // decimal MB/s
    case batteryPercent      // %
    case chargingWatts       // W
}

extension MetricSeries {
    /// Picks the best resolution for a range: raw samples for 5 minutes,
    /// 10-second rollups for 1 h / 6 h, 1-minute rollups for 24 h.
    public func chartValues(for range: ChartRange, endingAt now: TimeInterval) -> [TimedValue] {
        switch range {
        case .fiveMinutes:
            return fineValues(lastSeconds: range.seconds, endingAt: now)
        case .oneHour, .sixHours:
            return tenSecondRollups
                .filter { $0.bucketStart >= now - range.seconds && $0.bucketStart <= now + MetricSeries.tenSecondInterval }
                .map { TimedValue(time: $0.bucketStart, value: $0.mean) }
        case .twentyFourHours:
            return oneMinuteRollups
                .filter { $0.bucketStart >= now - range.seconds && $0.bucketStart <= now + MetricSeries.oneMinuteInterval }
                .map { TimedValue(time: $0.bucketStart, value: $0.mean) }
        case .sevenDays:
            return fiveMinuteRollups
                .filter { $0.bucketStart >= now - range.seconds && $0.bucketStart <= now + MetricSeries.fiveMinuteInterval }
                .map { TimedValue(time: $0.bucketStart, value: $0.mean) }
        }
    }
}

extension HistoryStore {
    private static let gib = 1_073_741_824.0
    private static let gb = 1_000_000_000.0

    public func chartValues(for metric: HistoryMetric, range: ChartRange, endingAt now: TimeInterval) -> [TimedValue] {
        func convert(_ series: MetricSeries, _ transform: (Double) -> Double) -> [TimedValue] {
            series.chartValues(for: range, endingAt: now).map { TimedValue(time: $0.time, value: transform($0.value)) }
        }
        switch metric {
        case .cpuTotal: return cpuTotal.chartValues(for: range, endingAt: now)
        case .heatTierLoad: return heatTierLoad.chartValues(for: range, endingAt: now)
        case .memoryUsedGiB: return convert(memoryUsed) { $0 / Self.gib }
        case .compressedGiB: return convert(memoryCompressed) { $0 / Self.gib }
        case .memoryPressure: return memoryPressure.chartValues(for: range, endingAt: now)
        case .swapGiB: return convert(swapUsed) { $0 / Self.gib }
        case .dieTemp: return hottestDie.chartValues(for: range, endingAt: now)
        case .thermalState: return thermalState.chartValues(for: range, endingAt: now)
        case .diskFreeGB: return convert(diskAvailable) { $0 / Self.gb }
        case .dockerImageGB: return convert(dockerImageUsed) { $0 / Self.gb }
        case .diskReadMBs: return convert(diskReadRate) { $0 / 1_000_000.0 }
        case .diskWriteMBs: return convert(diskWriteRate) { $0 / 1_000_000.0 }
        case .netRxMBs: return convert(networkRxRate) { $0 / 1_000_000.0 }
        case .netTxMBs: return convert(networkTxRate) { $0 / 1_000_000.0 }
        case .batteryPercent: return batteryPercent.chartValues(for: range, endingAt: now)
        case .chargingWatts: return chargingWatts.chartValues(for: range, endingAt: now)
        }
    }
}
