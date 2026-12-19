import CPrivateSensors
import Foundation

/// Output of `eye-probe`. Grows a section per milestone; kept Codable so
/// reports from different Macs can be diffed and archived.
public struct ProbeReport: Sendable, Codable {
    public let tool: String
    public let milestone: String
    public let topology: ChipInfo
    public let privateSensorCapabilities: UInt32
    public let notes: [String]

    public init(
        tool: String = "eye-probe",
        milestone: String,
        topology: ChipInfo,
        privateSensorCapabilities: UInt32,
        notes: [String]
    ) {
        self.tool = tool
        self.milestone = milestone
        self.topology = topology
        self.privateSensorCapabilities = privateSensorCapabilities
        self.notes = notes
    }

    /// Collects a fresh report for the current machine.
    public static func current() -> ProbeReport {
        ProbeReport(
            milestone: "M0",
            topology: Topology.current(),
            privateSensorCapabilities: eop_private_sensor_capabilities(),
            notes: [
                "Topology discovery wired (hw.perflevel* based, no hardcoded core names).",
                "Samplers (CPU, memory, thermal, disk, battery, processes, sensors) land in M1.",
                "Docker socket + container attribution land in M3.",
            ]
        )
    }

    public func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }

    public func textDescription() -> String {
        var lines: [String] = []
        lines.append("eye-probe · \(milestone)")
        lines.append("")
        lines.append("Machine")
        lines.append("  model            \(topology.modelIdentifier)")
        lines.append("  chip             \(topology.brandString)")
        lines.append("  macOS            \(topology.osVersion)")
        lines.append(
            String(
                format: "  memory           %.1f GiB (%llu bytes)",
                topology.memoryGiB,
                topology.memoryBytes
            )
        )
        lines.append("  cores            \(topology.physicalCores) physical / \(topology.logicalCores) logical")
        lines.append("")
        lines.append("Performance levels")
        if topology.performanceLevels.isEmpty {
            lines.append("  (none reported)")
        } else {
            for level in topology.performanceLevels {
                let marker = level.index == 0 ? " (heat tier)" : ""
                lines.append(
                    "  tier \(level.index)  \(level.name.padding(toLength: 12, withPad: " ", startingAt: 0))"
                        + "\(level.physicalCores) physical / \(level.logicalCores) logical\(marker)"
                )
            }
        }
        lines.append("")
        lines.append("Private sensor backends")
        lines.append(
            String(
                format: "  capabilities     0x%08X (none compiled yet — M1 wires SMC + HID)",
                privateSensorCapabilities
            )
        )
        lines.append("")
        lines.append("Notes")
        for note in notes {
            lines.append("  - \(note)")
        }
        return lines.joined(separator: "\n")
    }
}
