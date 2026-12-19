import EyeOfProvidenceCore
import Foundation
import Testing

@Suite("ProbeReport")
struct ProbeReportTests {
    private func sampleReport() -> ProbeReport {
        let chip = ChipInfo(
            modelIdentifier: "Mac17,3",
            brandString: "Apple M5",
            osVersion: "27.2.1",
            logicalCores: 10,
            physicalCores: 10,
            memoryBytes: 17_179_869_184,
            performanceLevels: [
                PerformanceLevel(index: 0, name: "Super", physicalCores: 4, logicalCores: 4),
                PerformanceLevel(index: 1, name: "Efficiency", physicalCores: 6, logicalCores: 6),
            ]
        )
        return ProbeReport(
            milestone: "M0",
            topology: chip,
            privateSensorCapabilities: 0,
            notes: ["sample"]
        )
    }

    @Test("Text output includes topology, tiers and heat-tier marker")
    func textDescription() {
        let text = sampleReport().textDescription()
        #expect(text.contains("Apple M5"))
        #expect(text.contains("Mac17,3"))
        #expect(text.contains("27.2.1"))
        #expect(text.contains("Super"))
        #expect(text.contains("Efficiency"))
        #expect(text.contains("heat tier"))
        #expect(text.contains("16.0 GiB"))
    }

    @Test("JSON output round-trips")
    func jsonRoundTrip() throws {
        let report = sampleReport()
        let json = try report.jsonString()
        let decoded = try JSONDecoder().decode(ProbeReport.self, from: Data(json.utf8))
        #expect(decoded.topology == report.topology)
        #expect(decoded.milestone == "M0")
    }
}
