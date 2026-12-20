import Foundation

public struct DockerContainerInfo: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    /// Compose service name when present, otherwise the container name without leading slash.
    public let displayName: String
    public let composeService: String?
    public let composeProject: String?
    public let image: String
    public let state: String

    public init(
        id: String,
        displayName: String,
        composeService: String?,
        composeProject: String?,
        image: String,
        state: String
    ) {
        self.id = id
        self.displayName = displayName
        self.composeService = composeService
        self.composeProject = composeProject
        self.image = image
        self.state = state
    }
}

public struct DockerContainerStats: Sendable, Codable, Equatable {
    public let containerID: String
    /// 100% = one fully busy core (Docker CLI convention).
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let memoryLimitBytes: UInt64
    public let networkRxBytes: UInt64
    public let networkTxBytes: UInt64
    public let blockReadBytes: UInt64
    public let blockWriteBytes: UInt64
    public let pids: Int

    public init(
        containerID: String,
        cpuPercent: Double,
        memoryBytes: UInt64,
        memoryLimitBytes: UInt64,
        networkRxBytes: UInt64,
        networkTxBytes: UInt64,
        blockReadBytes: UInt64,
        blockWriteBytes: UInt64,
        pids: Int
    ) {
        self.containerID = containerID
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.memoryLimitBytes = memoryLimitBytes
        self.networkRxBytes = networkRxBytes
        self.networkTxBytes = networkTxBytes
        self.blockReadBytes = blockReadBytes
        self.blockWriteBytes = blockWriteBytes
        self.pids = pids
    }
}

/// Engine-side memory insight: how much RAM the Docker VM reserves (guest
/// memory limit from `GET /info`) versus what its containers actually use.
public struct DockerMemorySummary: Sendable, Equatable {
    public let limitBytes: UInt64
    public let containersUsedBytes: UInt64

    public init(limitBytes: UInt64, containersUsedBytes: UInt64) {
        self.limitBytes = limitBytes
        self.containersUsedBytes = containersUsedBytes
    }
}

/// Top-consumer child row for a container inside the Docker VM group.
public struct CulpritChild: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let isPaused: Bool

    public init(id: String, name: String, cpuPercent: Double, memoryBytes: UInt64, isPaused: Bool = false) {
        self.id = id
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.isPaused = isPaused
    }
}
