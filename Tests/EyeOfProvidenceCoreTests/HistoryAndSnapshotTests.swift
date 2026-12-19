import EyeOfProvidenceCore
import Foundation
import Testing

@Suite("RingBuffer")
struct RingBufferTests {
    @Test("Appending past capacity overwrites the oldest elements in order")
    func wrapAround() {
        var buffer = RingBuffer<Int>(capacity: 4)
        for value in 1...6 { buffer.append(value) }
        #expect(buffer.count == 4)
        #expect(buffer.isFull)
        #expect(buffer.elements == [3, 4, 5, 6])

        buffer.append(7)
        #expect(buffer.elements == [4, 5, 6, 7])

        buffer.removeAll()
        #expect(buffer.isEmpty)
        buffer.append(10)
        #expect(buffer.elements == [10])
    }

    @Test("Capacity is clamped to at least one element")
    func minimumCapacity() {
        var buffer = RingBuffer<Int>(capacity: 0)
        buffer.append(1)
        buffer.append(2)
        #expect(buffer.elements == [2])
    }
}

@Suite("MetricSeries")
struct MetricSeriesTests {
    @Test("Fine buffer keeps the most recent 600 samples")
    func fineCapacity() {
        var series = MetricSeries()
        for index in 0..<650 {
            series.record(Double(index), at: Double(index))
        }
        let values = series.fineValues
        #expect(values.count == MetricSeries.fineCapacity)
        #expect(values.first?.value == 50)
        #expect(values.last?.value == 649)
    }

    @Test("Five-minute window filters by timestamp")
    func window() {
        var series = MetricSeries()
        for second in 0..<320 {
            series.record(Double(second), at: Double(second))
        }
        let recent = series.fineValues(lastSeconds: 300, endingAt: 319)
        // Cutoff is 319 − 300 = 19, inclusive: timestamps 19…319 → 301 samples.
        #expect(recent.count == 301)
        #expect(recent.first?.time == 19)
        #expect(recent.last?.time == 319)
    }

    @Test("Ten-second rollups accumulate mean, peak and count per timestamp bucket")
    func tenSecondRollup() {
        var series = MetricSeries()
        series.record(10, at: 0.0)
        series.record(30, at: 4.0)
        series.record(20, at: 9.9)
        // Next sample crosses into the next 10 s bucket, finalizing the first.
        series.record(100, at: 10.0)

        let rollups = series.tenSecondRollups
        #expect(rollups.count == 1)
        #expect(rollups[0].bucketStart == 0)
        #expect(rollups[0].mean == 20)
        #expect(rollups[0].peak == 30)
        #expect(rollups[0].count == 3)

        series.flush()
        #expect(series.tenSecondRollups.count == 2)
        #expect(series.tenSecondRollups[1].bucketStart == 10)
        #expect(series.tenSecondRollups[1].peak == 100)
        #expect(series.tenSecondRollups[1].count == 1)
    }

    @Test("One-minute rollups bucket independently of cadence")
    func oneMinuteRollup() {
        var series = MetricSeries()
        // 1 Hz in the first minute, 5 s cadence in the second minute.
        for second in 0..<60 {
            series.record(Double(second), at: Double(second))
        }
        for step in 0..<12 {
            let time = 60.0 + Double(step) * 5.0
            series.record(100.0, at: time)
        }
        series.flush()

        let minutes = series.oneMinuteRollups
        #expect(minutes.count == 2)
        #expect(minutes[0].bucketStart == 0)
        #expect(minutes[0].count == 60)
        #expect(minutes[0].peak == 59)
        #expect(abs(minutes[0].mean - 29.5) < 0.0001)
        #expect(minutes[1].bucketStart == 60)
        #expect(minutes[1].count == 12)
        #expect(minutes[1].mean == 100)
        #expect(abs(minutes[1].peak - 100) < 0.0001)
    }

    @Test("Gaps from sleep or pause finalize buckets without distortion")
    func gaps() {
        var series = MetricSeries()
        series.record(50, at: 5)
        series.record(70, at: 8)
        // Long pause: next sample arrives five minutes later.
        series.record(10, at: 308)
        let rollups = series.tenSecondRollups
        #expect(rollups.count == 1)
        #expect(rollups[0].mean == 60)
        #expect(rollups[0].peak == 70)
        #expect(rollups[0].count == 2)
    }

    @Test("Rollup rings keep only their fixed capacity (24 h of minutes, 6 h of ten-second buckets)")
    func rollupCapacity() {
        var minutes = MetricSeries()
        // 1,441 one-minute buckets, one sample each.
        for bucket in 0..<(MetricSeries.oneMinuteCapacity + 1) {
            minutes.record(Double(bucket), at: Double(bucket) * 60.0)
        }
        minutes.flush()
        let minuteRollups = minutes.oneMinuteRollups
        #expect(minuteRollups.count == MetricSeries.oneMinuteCapacity)
        #expect(minuteRollups.first?.bucketStart == 60)
        #expect(minuteRollups.last?.bucketStart == Double(MetricSeries.oneMinuteCapacity) * 60.0)

        var tens = MetricSeries()
        for bucket in 0..<(MetricSeries.tenSecondCapacity + 5) {
            tens.record(Double(bucket), at: Double(bucket) * 10.0)
        }
        tens.flush()
        let tenRollups = tens.tenSecondRollups
        #expect(tenRollups.count == MetricSeries.tenSecondCapacity)
        #expect(tenRollups.first?.bucketStart == 50)
    }
}

@Suite("HistoryStore")
struct HistoryStoreTests {
    private func snapshot(cpu: CPUSample?, hottest: Double?) -> MetricsSnapshot {
        let memory = MemorySample(
            totalBytes: 16 * 1_073_741_824,
            usedBytes: 8 * 1_073_741_824,
            appBytes: 4 * 1_073_741_824,
            wiredBytes: 2 * 1_073_741_824,
            compressedBytes: 2 * 1_073_741_824,
            cachedBytes: 1 * 1_073_741_824,
            freeBytes: 1 * 1_073_741_824,
            swapUsedBytes: 512 * 1_048_576,
            swapTotalBytes: 1 * 1_073_741_824,
            pressure: .normal,
            pressureRawValue: 1
        )
        let temperature = hottest.map {
            TemperatureReading(
                source: "SMC",
                hottestDieC: $0,
                averageCPUDieC: $0 - 3,
                gpuHottestC: nil,
                sensors: []
            )
        }
        return MetricsSnapshot(
            timestamp: Date(),
            uptime: 100,
            cpu: cpu,
            memory: memory,
            thermal: ThermalSample(state: .nominal, pressureLevel: 0, temperature: temperature),
            disk: DiskSample(mountPath: "/", totalBytes: 100, availableBytes: 50, strictFreeBytes: 40),
            battery: .absent,
            processes: [],
            selfUsage: nil
        )
    }

    @Test("Records CPU, heat tier, memory, swap and temperature when present")
    func records() {
        let store = HistoryStore()
        let cpu = CPUSample(totalPercent: 42, perCorePercent: [42], tiers: [], heatTierPercent: 61, loadAverage: .zero)
        store.record(snapshot(cpu: cpu, hottest: 72.5), at: 100)
        store.record(snapshot(cpu: nil, hottest: nil), at: 101)

        #expect(store.cpuTotal.fineValues.count == 1)
        #expect(store.cpuTotal.fineValues.first?.value == 42)
        #expect(store.heatTierLoad.fineValues.first?.value == 61)
        let expectedMemory: Double = 8 * 1_073_741_824
        let expectedSwap: Double = 512 * 1_048_576
        #expect(store.memoryUsed.fineValues.count == 2)
        #expect(store.memoryUsed.fineValues.first?.value == expectedMemory)
        #expect(store.swapUsed.fineValues.first?.value == expectedSwap)
        #expect(store.hottestDie.fineValues.count == 1)
        #expect(store.hottestDie.fineValues.first?.value == 72.5)
    }
}

@Suite("Snapshot ranking")
struct SnapshotRankingTests {
    private func snapshot(processes: [ProcessSample]) -> MetricsSnapshot {
        MetricsSnapshot(
            timestamp: Date(),
            uptime: 10,
            cpu: nil,
            memory: MemorySample(totalBytes: 0, usedBytes: 0, appBytes: 0, wiredBytes: 0, compressedBytes: 0, cachedBytes: 0, freeBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pressure: .normal, pressureRawValue: 1),
            thermal: ThermalSample(state: .nominal, pressureLevel: nil, temperature: nil),
            disk: DiskSample(mountPath: "/", totalBytes: 0, availableBytes: 0, strictFreeBytes: 0),
            battery: .absent,
            processes: processes,
            selfUsage: nil
        )
    }

    @Test("Top CPU drops idle processes and breaks ties by memory")
    func topCPU() {
        let snapshot = snapshot(processes: [
            ProcessSample(pid: 1, name: "idle", cpuPercent: 0.0, residentBytes: 10),
            ProcessSample(pid: 2, name: "busy", cpuPercent: 90, residentBytes: 10),
            ProcessSample(pid: 3, name: "busyBig", cpuPercent: 90, residentBytes: 20),
            ProcessSample(pid: 4, name: "warm", cpuPercent: 5, residentBytes: 1),
        ])
        let top = snapshot.topByCPU(2)
        #expect(top.map(\.pid) == [3, 2])
        #expect(snapshot.topByCPU(10).allSatisfy { $0.pid != 1 })
    }

    @Test("Top memory sorts by resident bytes then CPU")
    func topMemory() {
        let snapshot = snapshot(processes: [
            ProcessSample(pid: 1, name: "a", cpuPercent: 1, residentBytes: 100),
            ProcessSample(pid: 2, name: "b", cpuPercent: 50, residentBytes: 100),
            ProcessSample(pid: 3, name: "c", cpuPercent: 0, residentBytes: 300),
        ])
        #expect(snapshot.topByMemory(2).map(\.pid) == [3, 2])
    }
}
