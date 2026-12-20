import EyeOfProvidenceCore
import Foundation
import Testing

@Suite("Chart data")
struct ChartDataTests {
    @Test("Range picker logic: fine samples for 5m, 10 s rollups for 1h/6h, 1 min rollups for 24h")
    func rangeResolution() {
        var series = MetricSeries()
        // 10 minutes of 1 Hz samples: 0…599 s.
        for second in 0..<600 {
            series.record(Double(second), at: Double(second))
        }
        series.flush()

        let fiveMinutes = series.chartValues(for: .fiveMinutes, endingAt: 599)
        #expect(fiveMinutes.count == 301) // 299…599 inclusive
        #expect(fiveMinutes.first?.time == 299)
        #expect(fiveMinutes.last?.time == 599)

        let oneHour = series.chartValues(for: .oneHour, endingAt: 599)
        // Ten 10-second buckets were closed by the next sample, plus one flushed.
        #expect(oneHour.count == 60)
        #expect(oneHour.first?.value == 4.5) // mean of 0…9
        #expect(oneHour.last?.time == 590)

        let sixHours = series.chartValues(for: .sixHours, endingAt: 599)
        #expect(sixHours.count == oneHour.count)

        let twentyFourHours = series.chartValues(for: .twentyFourHours, endingAt: 599)
        #expect(twentyFourHours.count == 10)
        #expect(twentyFourHours.first?.time == 0)
        #expect(twentyFourHours.first?.value == 29.5) // mean of 0…59
    }

    @Test("Ranges exclude rollups older than the window")
    func windowFiltering() {
        var series = MetricSeries()
        // One sample every 10 seconds for 2 hours.
        for step in 0..<720 {
            series.record(Double(step), at: Double(step) * 10.0)
        }
        series.flush()
        let now = 7190.0

        let oneHour = series.chartValues(for: .oneHour, endingAt: now)
        #expect(oneHour.count == 361) // buckets 360…720, inclusive of the open bucket edge
        #expect(oneHour.allSatisfy { $0.time >= now - 3600 })

        let sixHours = series.chartValues(for: .sixHours, endingAt: now)
        #expect(sixHours.count == 720)
    }

    @Test("HistoryStore reports display units for every charted metric")
    func displayUnits() {
        let store = HistoryStore()
        let gib: Double = 1_073_741_824
        let memory = MemorySample(
            totalBytes: 16 * 1_073_741_824,
            usedBytes: 12 * 1_073_741_824,
            appBytes: 6 * 1_073_741_824,
            wiredBytes: 2 * 1_073_741_824,
            compressedBytes: 4 * 1_073_741_824,
            cachedBytes: 1 * 1_073_741_824,
            freeBytes: 1 * 1_073_741_824,
            swapUsedBytes: 2 * 1_073_741_824,
            swapTotalBytes: 4 * 1_073_741_824,
            pressure: .warning,
            pressureRawValue: 2
        )
        let snapshot = MetricsSnapshot(
            timestamp: Date(),
            uptime: 50,
            cpu: Fixtures.cpu(total: 42, heat: 61),
            memory: memory,
            thermal: Fixtures.thermal(state: .fair, die: 72.5),
            disk: Fixtures.disk(available: 200_000_000_000, total: 500_000_000_000, docker: 31_500_000_000),
            battery: BatterySample(
                isPresent: true,
                percent: 75,
                isCharging: true,
                isOnAC: true,
                timeRemainingMinutes: nil,
                chargingWatts: 14.5,
                adapterWatts: 30
            ),
            processes: [],
            selfUsage: nil,
            network: NetworkSample(
                receivedBytesPerSecond: 2_500_000,
                sentBytesPerSecond: 500_000,
                totalReceivedBytes: 1_000_000_000,
                totalSentBytes: 100_000_000
            )
        )
        store.record(snapshot, at: 50)

        func last(_ metric: HistoryMetric) -> Double? {
            store.chartValues(for: metric, range: .fiveMinutes, endingAt: 50).last?.value
        }

        #expect(last(.cpuTotal) == 42)
        #expect(last(.heatTierLoad) == 61)
        #expect(abs((last(.memoryUsedGiB) ?? 0) - 12.0) < 0.0001)
        #expect(abs((last(.compressedGiB) ?? 0) - 4.0) < 0.0001)
        #expect(abs((last(.swapGiB) ?? 0) - 2.0) < 0.0001)
        #expect(last(.memoryPressure) == 1)
        #expect(last(.dieTemp) == 72.5)
        #expect(last(.thermalState) == 1)
        #expect(abs((last(.diskFreeGB) ?? 0) - 200.0) < 0.0001)
        #expect(abs((last(.dockerImageGB) ?? 0) - 31.5) < 0.0001)
        #expect(abs((last(.netRxMBs) ?? 0) - 2.5) < 0.0001)
        #expect(abs((last(.netTxMBs) ?? 0) - 0.5) < 0.0001)
        #expect(last(.batteryPercent) == 75)
        #expect(last(.chargingWatts) == 14.5)
        _ = gib
    }

    @Test("ChartRange metadata")
    func rangeMetadata() {
        #expect(ChartRange.allCases.map(\.title) == ["5m", "1h", "6h", "24h", "7d"])
        #expect(ChartRange.fiveMinutes.seconds == 300)
        #expect(ChartRange.oneHour.seconds == 3600)
        #expect(ChartRange.sixHours.seconds == 21_600)
        #expect(ChartRange.twentyFourHours.seconds == 86_400)
        #expect(ChartRange.sevenDays.seconds == 604_800)
    }

    @Test("7d range reads 5-minute rollups; ring holds 7 days (2016 buckets)")
    func sevenDayRange() {
        var series = MetricSeries()
        for step in 0..<(8 * 288) {
            series.record(Double(step), at: Double(step) * 300.0)
        }
        series.flush()
        let now = Double(8 * 288 - 1) * 300.0
        let week = series.chartValues(for: .sevenDays, endingAt: now)
        #expect(week.count <= MetricSeries.fiveMinuteCapacity)
        #expect(week.count == 2016)
        #expect(week.allSatisfy { $0.time >= now - 604_800 })
    }

    @Test("SQLite history store round-trips 5-minute rollups and events")
    func sqliteRoundTrip() throws {
        let path = NSTemporaryDirectory() + "eop-history-test-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let db = try #require(HistoryDatabase(path: path))

        let store = HistoryStore()
        for t in stride(from: 0.0, through: 899.0, by: 10.0) {
            store.cpuTotal.record(t, at: t)
        }
        var watermarks: [String: TimeInterval] = [:]
        let uptimeNow = 901.0
        let wallNow = 1_800_000_000.0
        db.saveNewRollups(store: store, uptimeNow: uptimeNow, wallNow: wallNow, lastSaved: &watermarks)
        #expect(watermarks["cpuTotal"] != nil)
        let previous = watermarks["cpuTotal"]
        db.saveNewRollups(store: store, uptimeNow: uptimeNow, wallNow: wallNow, lastSaved: &watermarks)
        #expect(watermarks["cpuTotal"] == previous)

        let loaded = db.loadRollups(since: wallNow - 604_800)
        let cpu = try #require(loaded["cpuTotal"])
        #expect(cpu.count == 2)
        #expect(cpu[0].count == 30)

        let events = [
            AlertEvent(id: "e1", rule: .memoryPressure, title: "Warning", body: "swap", level: .elevated, firedAt: 100, clearedAt: 200),
            AlertEvent(id: "e2", rule: .cpuCulprit, title: "CPU", body: "busy", level: .high, firedAt: 300, clearedAt: nil),
        ]
        db.replaceEvents(events)
        #expect(db.loadEvents() == events)
    }
}
