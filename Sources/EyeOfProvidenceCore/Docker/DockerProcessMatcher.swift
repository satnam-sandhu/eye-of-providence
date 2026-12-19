import Foundation

/// Identifies host processes that belong to a local container engine VM so
/// they can be folded into one culprit group.
public enum DockerProcessMatcher {
    /// Group identifier used for the folded Docker/engine row in Top Consumers.
    public static let groupID = "docker-vm-group"

    public struct EngineMatch: Sendable, Equatable {
        public let label: String
        public let bundlePath: String?

        public init(label: String, bundlePath: String?) {
            self.label = label
            self.bundlePath = bundlePath
        }
    }

    /// Direct match: the process executable lives inside a known engine bundle
    /// or helper location.
    public static func directMatch(name: String, executablePath: String?) -> EngineMatch? {
        let path = executablePath?.lowercased() ?? ""
        let lowerName = name.lowercased()

        if path.contains("/docker.app/") {
            // Docker Desktop UI, backend, build, virtualization helper, CLI plugins.
            return EngineMatch(label: "Docker Desktop VM", bundlePath: "/Applications/Docker.app")
        }
        if path.contains("/orbstack.app/") || path.contains("/.orbstack/") || lowerName.contains("orbstack") {
            return EngineMatch(label: "OrbStack VM", bundlePath: "/Applications/OrbStack.app")
        }
        if path.contains("/.colima/") || (lowerName.hasPrefix("qemu-system") && path.contains("lima")) {
            return EngineMatch(label: "Colima VM", bundlePath: nil)
        }
        if path.contains("rancher-desktop") || path.contains("/rancher desktop.app/") {
            return EngineMatch(label: "Rancher Desktop VM", bundlePath: "/Applications/Rancher Desktop.app")
        }
        // Apple's Virtualization.framework VM service without a bundle path
        // cannot be attributed to an engine on its own; the caller attaches
        // it only when an engine was detected directly.
        return nil
    }

    /// The generic Apple Virtualization.framework VM process used by Docker
    /// Desktop (and others). Only attributed when an engine is present.
    ///
    /// Note: `proc_name` truncates process names to 32 characters
    /// ("com.apple.Virtualization.Virtua"), so the executable path is the
    /// reliable signal.
    public static func isGenericVirtualizationVM(name: String, executablePath: String?) -> Bool {
        let lowerName = name.lowercased()
        let path = executablePath?.lowercased() ?? ""
        if path.contains("virtualization.framework") && path.contains("com.apple.virtualization.virtualmachine") {
            return true
        }
        // Covers the full name and its 32-character truncation ("...Virtua").
        return lowerName.hasPrefix("com.apple.virtualization.virtua")
    }
}
