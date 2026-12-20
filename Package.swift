// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EyeOfProvidence",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "EyeOfProvidenceCore", targets: ["EyeOfProvidenceCore"]),
        .executable(name: "EyeOfProvidenceApp", targets: ["EyeOfProvidenceApp"]),
        .executable(name: "eye-probe", targets: ["eye-probe"]),
    ],
    targets: [
        .target(
            name: "CPrivateSensors",
            path: "Sources/CPrivateSensors"
        ),
        .target(
            name: "EyeOfProvidenceCore",
            dependencies: ["CPrivateSensors"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "EyeOfProvidenceApp",
            dependencies: ["EyeOfProvidenceCore"]
        ),
        .executableTarget(
            name: "eye-probe",
            dependencies: ["EyeOfProvidenceCore"]
        ),
        .testTarget(
            name: "EyeOfProvidenceCoreTests",
            dependencies: ["EyeOfProvidenceCore"]
        ),
    ]
)
