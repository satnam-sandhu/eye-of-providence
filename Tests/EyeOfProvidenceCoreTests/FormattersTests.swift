import EyeOfProvidenceCore
import Testing

@Suite("Formatters")
struct FormattersTests {
    @Test("CPU percentages: one decimal under 10, whole numbers from 10 up")
    func cpuPercent() {
        #expect(Formatters.cpuPercent(0) == "0.0%")
        #expect(Formatters.cpuPercent(3.04) == "3.0%")
        #expect(Formatters.cpuPercent(9.96) == "10.0%")
        #expect(Formatters.cpuPercent(10) == "10%")
        #expect(Formatters.cpuPercent(38.4) == "38%")
        #expect(Formatters.cpuPercent(280.4) == "280%")
        #expect(Formatters.cpuPercent(412) == "412%")
    }

    @Test("Temperature rounds to whole degrees")
    func temperature() {
        #expect(Formatters.temperature(61.4) == "61°")
        #expect(Formatters.temperature(61.6) == "62°")
        #expect(Formatters.temperature(95) == "95°")
    }

    @Test("Memory and swap use binary GiB with a GB label")
    func memory() {
        let gib: UInt64 = 1_073_741_824
        #expect(Formatters.memoryGB(16 * gib) == "16.0 GB")
        #expect(Formatters.memoryGB(UInt64(3.18 * Double(gib))) == "3.2 GB")
        #expect(Formatters.memoryGB(128 * gib) == "128 GB")
        #expect(Formatters.memoryGBValue(16 * gib) == 16.0)
    }

    @Test("Disk uses decimal GB to match Finder")
    func disk() {
        #expect(Formatters.diskGB(494_380_000_000) == "494 GB")
        #expect(Formatters.diskGB(249_300_000_000) == "249 GB")
        #expect(Formatters.diskGB(12_000_000_000) == "12.0 GB")
        #expect(Formatters.diskGB(31_100_000_000) == "31.1 GB")
        #expect(Formatters.diskGBValue(500_000_000_000) == 500.0)
    }

    @Test("Megabytes for process rows")
    func megabytes() {
        let mb: UInt64 = 1_048_576
        #expect(Formatters.megabytes(60 * mb) == "60.0 MB")
        #expect(Formatters.megabytes(321 * mb) == "321 MB")
        #expect(Formatters.megabytes(1536 * mb) == "1.5 GB")
    }

    @Test("Durations")
    func duration() {
        #expect(Formatters.durationShort(5) == "5 s")
        #expect(Formatters.durationShort(59.9) == "59 s")
        #expect(Formatters.durationShort(60) == "1 min")
        #expect(Formatters.durationShort(125) == "2 min")
        #expect(Formatters.durationShort(3600) == "1 h 0 min")
        #expect(Formatters.durationShort(3720) == "1 h 2 min")
    }
}

@Suite("MetricSeries average")
struct MetricSeriesAverageTests {
    @Test("Average over trailing window ignores older samples")
    func average() {
        var series = MetricSeries()
        series.record(10, at: 0)
        series.record(50, at: 10)
        series.record(90, at: 40)
        series.record(70, at: 60)
        // Window [10, 70] includes 50, 90, 70 → mean 70.
        let mean = series.average(lastSeconds: 60, endingAt: 70)
        #expect(mean == 70)
        #expect(series.average(lastSeconds: 60, endingAt: -100) == nil)
    }
}
