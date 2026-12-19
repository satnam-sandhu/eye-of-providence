import Foundation

/// Finds a local Docker-compatible engine socket. Remote contexts are ignored
/// on purpose: Eye of Providence attributes local containers to the local VM.
public enum DockerSocketLocator {
    /// Ordered candidate socket paths, de-duplicated.
    public static func candidates(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        var paths: [String] = []
        if let host = environment["DOCKER_HOST"], host.hasPrefix("unix://") {
            let path = String(host.dropFirst("unix://".count))
            if !path.isEmpty { paths.append(path) }
        }
        paths.append(homeDirectory.appending(path: ".docker/run/docker.sock").path)
        paths.append(homeDirectory.appending(path: ".orbstack/run/docker.sock").path)
        paths.append(homeDirectory.appending(path: ".colima/default/docker.sock").path)
        paths.append("/var/run/docker.sock")

        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    /// First candidate that accepts a connection.
    public static func discover(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isConnectable: (String) -> Bool = { UnixHTTPClient.canConnect(path: $0) }
    ) -> String? {
        candidates(environment: environment, homeDirectory: homeDirectory).first(where: isConnectable)
    }

    /// Human label for the engine behind a socket path.
    public static func engineLabel(forSocketPath path: String) -> String {
        let lower = path.lowercased()
        if lower.contains("/.orbstack/") || lower.contains("orbstack") { return "OrbStack VM" }
        if lower.contains("/.colima/") || lower.contains("colima") { return "Colima VM" }
        if lower.contains("rancher-desktop") { return "Rancher Desktop VM" }
        return "Docker Desktop VM"
    }
}
