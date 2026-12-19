import EyeOfProvidenceCore
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") || arguments.contains("-h") {
    print(
        """
        eye-probe — Eye of Providence diagnostics

        USAGE
          eye-probe [--json] [--help]

        Prints chip topology, performance tiers and sensor-provider
        diagnostics for this Mac. Run it on any Apple Silicon machine to
        check portability.
        """
    )
    exit(0)
}

let report = ProbeReport.current()

if arguments.contains("--json") {
    do {
        print(try report.jsonString())
    } catch {
        FileHandle.standardError.write(Data("eye-probe: failed to encode report: \(error)\n".utf8))
        exit(1)
    }
} else {
    print(report.textDescription())
}
