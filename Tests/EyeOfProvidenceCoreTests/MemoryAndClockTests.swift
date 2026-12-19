import Darwin
import EyeOfProvidenceCore
import Testing

@Suite("Memory math")
struct MemoryMathTests {
    @Test("Pressure raw values map to XNU levels")
    func pressureMapping() {
        #expect(MemoryMath.pressureLevel(raw: nil) == .normal)
        #expect(MemoryMath.pressureLevel(raw: 0) == .normal)
        #expect(MemoryMath.pressureLevel(raw: 1) == .normal)
        #expect(MemoryMath.pressureLevel(raw: 2) == .warning)
        #expect(MemoryMath.pressureLevel(raw: 3) == .warning)
        #expect(MemoryMath.pressureLevel(raw: 4) == .critical)
        #expect(MemoryMath.pressureLevel(raw: 9) == .critical)
    }

    @Test("Used memory is app + wired + compressed")
    func usedMemory() {
        let used = MemoryMath.usedBytes(appBytes: 4_000_000_000, wiredBytes: 3_000_000_000, compressedBytes: 6_500_000_000)
        #expect(used == 13_500_000_000)
    }

    @Test("Pressure display names")
    func displayNames() {
        #expect(MemoryPressureLevel.normal.displayName == "Normal")
        #expect(MemoryPressureLevel.warning.displayName == "Warning")
        #expect(MemoryPressureLevel.critical.displayName == "Critical")
    }
}

@Suite("Monotonic clock")
struct MonotonicClockTests {
    @Test("Mach absolute ticks convert to nanoseconds using the host timebase")
    func timebaseConversion() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let ticks: UInt64 = 1_000_000
        let expected = UInt64((Double(ticks) * Double(info.numer) / Double(info.denom)).rounded())
        #expect(MonotonicClock.absoluteTicksToNanoseconds(ticks) == expected)
        // Zero always maps to zero.
        #expect(MonotonicClock.absoluteTicksToNanoseconds(0) == 0)
    }
}
