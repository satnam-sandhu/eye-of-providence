import Foundation

/// Parsing helpers for Docker Engine API payloads. Pure and fixture-testable.
public enum DockerResponseParser {
    private struct RawContainer: Decodable {
        let Id: String
        let Names: [String]?
        let Image: String?
        let Labels: [String: String]?
        let State: String?
    }

    /// Decodes `GET /containers/json` into running containers with compose
    /// service names where available.
    public static func parseContainerList(_ data: Data) throws -> [DockerContainerInfo] {
        let raw = try JSONDecoder().decode([RawContainer].self, from: data)
        return raw.compactMap { item in
            let state = (item.State ?? "").lowercased()
            guard state.isEmpty || state == "running" || state == "paused" else { return nil }
            let labels = item.Labels ?? [:]
            let service = labels["com.docker.compose.service"].flatMap { $0.isEmpty ? nil : $0 }
            let project = labels["com.docker.compose.project"].flatMap { $0.isEmpty ? nil : $0 }
            let rawName = (item.Names?.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let display = service ?? (rawName.isEmpty ? String(item.Id.prefix(12)) : rawName)
            return DockerContainerInfo(
                id: item.Id,
                displayName: display,
                composeService: service,
                composeProject: project,
                image: item.Image ?? "",
                state: state.isEmpty ? "running" : state
            )
        }
    }
}

public enum DockerStatsParser {
    /// Parses one `/containers/{id}/stats` JSON document. CPU% follows the
    /// Docker CLI formula: (cpuΔ / systemΔ) × online CPUs × 100, where 100% is
    /// one fully busy core and the ceiling is onlineCPUs × 100 (1,000% on a
    /// 10-core machine; the ratio is clamped there). Memory excludes inactive
    /// file cache like the CLI.
    public static func parse(_ data: Data) -> DockerContainerStats? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let containerID = root["id"] as? String ?? ""

        // CPU
        let cpu = root["cpu_stats"] as? [String: Any] ?? [:]
        let previous = root["precpu_stats"] as? [String: Any] ?? [:]
        let cpuUsage = cpu["cpu_usage"] as? [String: Any] ?? [:]
        let previousUsage = previous["cpu_usage"] as? [String: Any] ?? [:]
        let total = uint64(cpuUsage["total_usage"])
        let previousTotal = uint64(previousUsage["total_usage"])
        let system = uint64(cpu["system_cpu_usage"])
        let previousSystem = uint64(previous["system_cpu_usage"])
        let onlineCPUs = uint64(cpu["online_cpus"])
            ?? UInt64((cpuUsage["percpu_usage"] as? [Any])?.count ?? 0)

        var cpuPercent = 0.0
        if let total, let previousTotal, let system, let previousSystem,
           total >= previousTotal, system > previousSystem {
            let cpuDelta = Double(total - previousTotal)
            let systemDelta = Double(system - previousSystem)
            let cpus = onlineCPUs > 0 ? Double(onlineCPUs) : 1.0
            // A container cannot consume more CPU time than elapsed across all
            // vCPUs. Streaming stats occasionally jitter above that (producing
            // values like 1,111% on a 10-core machine), so clamp to the core
            // count: 100% = one fully busy core, maximum = onlineCPUs × 100%.
            let ratio = min(max(cpuDelta / systemDelta, 0), 1.0)
            cpuPercent = ratio * cpus * 100.0
        }

        // Memory (usage minus inactive file cache, matching the Docker CLI)
        let memory = root["memory_stats"] as? [String: Any] ?? [:]
        let memoryUsage = uint64(memory["usage"]) ?? 0
        let memoryLimit = uint64(memory["limit"]) ?? 0
        let memoryStats = memory["stats"] as? [String: Any] ?? [:]
        var cache = uint64(memoryStats["total_inactive_file"])
            ?? uint64(memoryStats["inactive_file"])
            ?? uint64(memoryStats["cache"])
            ?? 0
        if cache > memoryUsage { cache = 0 }
        let memoryBytes = memoryUsage > cache ? memoryUsage - cache : 0

        // Network (sum across interfaces)
        var rx: UInt64 = 0
        var tx: UInt64 = 0
        if let networks = root["networks"] as? [String: Any] {
            for case let interface as [String: Any] in networks.values {
                rx &+= uint64(interface["rx_bytes"]) ?? 0
                tx &+= uint64(interface["tx_bytes"]) ?? 0
            }
        }

        // Block I/O (sum recursive entries by op)
        var blockRead: UInt64 = 0
        var blockWrite: UInt64 = 0
        if let blkio = root["blkio_stats"] as? [String: Any],
           let entries = blkio["io_service_bytes_recursive"] as? [[String: Any]] {
            for entry in entries {
                let value = uint64(entry["value"]) ?? 0
                let op = (entry["op"] as? String ?? "").lowercased()
                if op == "read" { blockRead &+= value }
                else if op == "write" { blockWrite &+= value }
            }
        }

        let pids = Int(uint64((root["pids_stats"] as? [String: Any])?["current"]) ?? 0)

        return DockerContainerStats(
            containerID: containerID,
            cpuPercent: cpuPercent,
            memoryBytes: memoryBytes,
            memoryLimitBytes: memoryLimit,
            networkRxBytes: rx,
            networkTxBytes: tx,
            blockReadBytes: blockRead,
            blockWriteBytes: blockWrite,
            pids: pids
        )
    }

    private static func uint64(_ value: Any?) -> UInt64? {
        if let number = value as? NSNumber { return number.uint64Value }
        if let text = value as? String { return UInt64(text) }
        return nil
    }
}

/// One-shot Docker Engine API client over the local Unix socket.
public final class DockerClient {
    public let socketPath: String
    private let http: UnixHTTPClient

    public init(socketPath: String) {
        self.socketPath = socketPath
        self.http = UnixHTTPClient(socketPath: socketPath)
    }

    public func ping() -> Bool {
        (try? http.get("/_ping", timeout: 2)) != nil
    }

    public func listContainers() throws -> [DockerContainerInfo] {
        let data = try http.get("/containers/json")
        return try DockerResponseParser.parseContainerList(data)
    }

    /// Opt-in action: stop a container gracefully (SIGTERM, then Docker's own
    /// kill timeout). Only ever called after an explicit user confirmation.
    public func stopContainer(id: String, timeoutSeconds: Int = 20) throws {
        let path = "/containers/\(id)/stop?t=\(timeoutSeconds)"
        do {
            _ = try http.post(path, timeout: TimeInterval(timeoutSeconds + 15))
        } catch UnixHTTPError.status(304) {
            // Already stopped — treat as success.
        }
    }

    /// Opt-in action: freeze all processes in a container (cgroup freezer).
    /// Only called after explicit user confirmation.
    public func pauseContainer(id: String) throws {
        do {
            _ = try http.post("/containers/\(id)/pause", timeout: 10)
        } catch UnixHTTPError.status(304) {
            // Already paused.
        }
    }

    /// Opt-in action: resume a paused container.
    public func unpauseContainer(id: String) throws {
        do {
            _ = try http.post("/containers/\(id)/unpause", timeout: 10)
        } catch UnixHTTPError.status(304) {
            // Not paused.
        }
    }

    /// Total memory of the Docker engine/VM (`MemTotal` from `GET /info`),
    /// i.e. the memory limit Docker Desktop is configured with.
    public func memoryTotalBytes() throws -> UInt64? {
        let data = try http.get("/info")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let number = root["MemTotal"] as? NSNumber { return number.uint64Value }
        return nil
    }
}
