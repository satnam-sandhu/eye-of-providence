import Combine
import EyeOfProvidenceCore
import Foundation

struct ContainerNetworkRow: Identifiable, Equatable {
    let id: String
    let name: String
    let rxBytes: UInt64
    let txBytes: UInt64
}

/// Owns the Docker Engine API connection: socket discovery, container list
/// refreshes, and per-container stats streams. Streams are open only while the
/// popover is visible; cached values stay for instant paint next time.
@MainActor
final class DockerService: ObservableObject {
    @Published private(set) var available = false
    @Published private(set) var engineLabel = "Docker Desktop VM"
    @Published private(set) var containers: [DockerContainerInfo] = []
    @Published private(set) var statsByContainerID: [String: DockerContainerStats] = [:]
    private(set) var socketPath: String?

    var onUpdate: (() -> Void)?

    private var client: DockerClient?
    private var streams: [String: DockerStatsStream] = [:]
    private var active = false
    private var lastListRefresh: TimeInterval = 0
    private let listRefreshInterval: TimeInterval = 10

    init() {
        discover()
    }

    private func discover() {
        if let path = DockerSocketLocator.discover() {
            socketPath = path
            client = DockerClient(socketPath: path)
            engineLabel = DockerSocketLocator.engineLabel(forSocketPath: path)
            available = true
        } else {
            socketPath = nil
            client = nil
            available = false
        }
    }

    /// Popover opened: rediscover if needed, refresh containers, open streams.
    func start() {
        if client == nil { discover() }
        active = true
        guard let client else { return }
        refreshContainers(using: client)
    }

    /// Popover closed: close every stats stream. Cached values stay until next open.
    func stop() {
        active = false
        for stream in streams.values { stream.stop() }
        streams.removeAll()
    }

    /// Called on each visible sampling tick (1 Hz).
    func tick() {
        guard active, let client else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastListRefresh >= listRefreshInterval {
            refreshContainers(using: client)
        }
    }

    /// Called on the engine's slow refresh even while hidden, so a Docker that
    /// was started after us is picked up on the next popover open.
    func refreshIfUnavailable() {
        if client == nil { discover() }
    }

    private func refreshContainers(using client: DockerClient) {
        lastListRefresh = ProcessInfo.processInfo.systemUptime
        do {
            let list = try client.listContainers()
            containers = list
            let liveIDs = Set(list.map(\.id))

            for (id, stream) in streams where !liveIDs.contains(id) {
                stream.stop()
                streams[id] = nil
                statsByContainerID[id] = nil
            }
            for container in list where streams[container.id] == nil {
                let stream = DockerStatsStream(
                    socketPath: client.socketPath,
                    containerID: container.id,
                    onStats: { [weak self] stats in
                        Task { @MainActor in self?.receive(stats) }
                    },
                    onEnd: { [weak self] in
                        Task { @MainActor in self?.streamEnded(container.id) }
                    }
                )
                streams[container.id] = stream
                stream.start()
            }
            onUpdate?()
        } catch {
            handleFailure()
        }
    }

    private func receive(_ stats: DockerContainerStats) {
        // Coalesce: don't publish per stream message (4 containers ≈ 4 UI
        // updates/s). The 1 Hz sampling tick picks up the latest values and
        // publishes once.
        statsByContainerID[stats.containerID] = stats
    }

    private func streamEnded(_ id: String) {
        if active { streams[id] = nil }
    }

    private func handleFailure() {
        for stream in streams.values { stream.stop() }
        streams.removeAll()
        client = nil
        socketPath = nil
        available = false
        containers = []
        statsByContainerID = [:]
        onUpdate?()
    }

    /// Container rows for the Docker culprit group, sorted by CPU then memory.
    func culpritChildren() -> [CulpritChild] {
        containers.map { info in
            let stats = statsByContainerID[info.id]
            return CulpritChild(
                id: info.id,
                name: info.displayName,
                cpuPercent: stats?.cpuPercent ?? 0,
                memoryBytes: stats?.memoryBytes ?? 0
            )
        }
        .sorted { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
            return lhs.memoryBytes > rhs.memoryBytes
        }
    }
}
