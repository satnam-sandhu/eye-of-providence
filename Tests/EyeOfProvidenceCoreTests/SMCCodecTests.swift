import EyeOfProvidenceCore
import Testing

@Suite("SMCCodec")
struct SMCCodecTests {
    @Test("FourCC packs big-endian and round-trips")
    func fourCC() throws {
        let key = try #require(SMCCodec.fourCC("Tp01"))
        #expect(key == 0x54703031)
        #expect(SMCCodec.string(fromFourCC: key) == "Tp01")
        #expect(SMCCodec.fourCC("Tp0") == nil)
        #expect(SMCCodec.fourCC("Tp011") == nil)
        #expect(SMCCodec.fourCC("#KEY") == 0x234B4559)
        #expect(SMCCodec.fourCC("flt ") == 0x666C7420)
    }

    @Test("Float decoding handles little-endian IEEE-754 flt values")
    func decodeFloat() throws {
        let type = try #require(SMCCodec.fourCC("flt "))
        func bytes(_ value: Float) -> [UInt8] {
            let bits = value.bitPattern
            return [UInt8(bits & 0xFF), UInt8((bits >> 8) & 0xFF), UInt8((bits >> 16) & 0xFF), UInt8((bits >> 24) & 0xFF)]
        }
        #expect(abs((SMCCodec.decodeFloat(bytes(61.5), type: type) ?? 0) - 61.5) < 0.0001)
        #expect(abs((SMCCodec.decodeFloat(bytes(-12.25), type: type) ?? 0) + 12.25) < 0.0001)
        #expect(SMCCodec.decodeFloat(bytes(42), type: type) == 42.0)

        // Non-float types and short payloads are rejected.
        let sp78 = try #require(SMCCodec.fourCC("sp78"))
        #expect(SMCCodec.decodeFloat(bytes(42), type: sp78) == nil)
        #expect(SMCCodec.decodeFloat([0x00, 0x00], type: type) == nil)
        // NaN is not a reading.
        #expect(SMCCodec.decodeFloat(bytes(.nan), type: type) == nil)
    }

    @Test("Plausible temperature window rejects garbage")
    func plausibility() {
        #expect(SMCCodec.isPlausibleTemperature(5.0))
        #expect(SMCCodec.isPlausibleTemperature(61.5))
        #expect(SMCCodec.isPlausibleTemperature(125.0))
        #expect(!SMCCodec.isPlausibleTemperature(4.9))
        #expect(!SMCCodec.isPlausibleTemperature(125.1))
        #expect(!SMCCodec.isPlausibleTemperature(0))
        #expect(!SMCCodec.isPlausibleTemperature(-5))
        #expect(!SMCCodec.isPlausibleTemperature(.infinity))
        #expect(!SMCCodec.isPlausibleTemperature(.nan))
    }

    @Test("SMC key families classify per chip generation")
    func classifySMC() {
        // M1/M2/M4/M5 style keys
        #expect(SMCCodec.classify(key: "Tp01") == .cpuPerformance)
        #expect(SMCCodec.classify(key: "Te05") == .cpuEfficiency)
        #expect(SMCCodec.classify(key: "Tg0G") == .gpu)
        // M3 style keys
        #expect(SMCCodec.classify(key: "Tf04") == .cpuOther)
        #expect(SMCCodec.classify(key: "Tf4A") == .cpuOther)
        #expect(SMCCodec.classify(key: "Tf14") == .gpu)
        #expect(SMCCodec.classify(key: "Tf2A") == .gpu)
        // Non-die sensors are ignored for the thermal tile
        #expect(SMCCodec.classify(key: "TH0x") == .other) // SSD
        #expect(SMCCodec.classify(key: "TB0T") == .other) // battery
        #expect(SMCCodec.classify(key: "Ts0P") == .other) // palm rest
        #expect(SMCCodec.classify(key: "TC0P") == .other) // legacy Intel key
    }

    @Test("HID service names classify into CPU and GPU families")
    func classifyHID() {
        #expect(SMCCodec.classifyHID(name: "PMU tdie3") == .cpuOther)
        #expect(SMCCodec.classifyHID(name: "pACC MTR Temp Sensor0") == .cpuOther)
        #expect(SMCCodec.classifyHID(name: "eACC MTR Temp Sensor3") == .cpuOther)
        #expect(SMCCodec.classifyHID(name: "GPU MTR Temp Sensor1") == .gpu)
        #expect(SMCCodec.classifyHID(name: "gas gauge battery") == .other)
        #expect(SMCCodec.classifyHID(name: "NAND CH0 temp") == .other)
    }

    @Test("CPU categories are recognised as CPU")
    func cpuCategory() {
        #expect(SensorCategory.cpuPerformance.isCPU)
        #expect(SensorCategory.cpuEfficiency.isCPU)
        #expect(SensorCategory.cpuOther.isCPU)
        #expect(!SensorCategory.gpu.isCPU)
        #expect(!SensorCategory.other.isCPU)
    }
}
