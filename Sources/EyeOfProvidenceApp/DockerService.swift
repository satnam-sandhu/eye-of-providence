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
    /// Docker VM guest-memory limit from `GET /info` (refreshed at most every 60 s).
    private(set) var vmMemoryLimitBytes: UInt64?
    private var lastInfoRefresh: TimeInterval = -.infinity

    var onUpdate: (() -> Void)?

    private var client: DockerClient?
    private var streams: [String: DockerStatsStream] = [:]
    private var active = false
    private var lastListRefresh: TimeInterval = 0
    private let listRefreshInterval: TimeInterval = 10

    // Rolling per-container CPU samples (one per stream message, ~1 Hz) so the
    // container rows show the same 1-minute average as host rows instead of a
    // noisy 1-second burst.
    struct CPUSample {
        let time: TimeInterval
        let cpuPercent: Double
    }
    private(set) var cpuSamples: [String: [CPUSample]] = [:]
    private let averageWindow: TimeInterval = 60
    private let sampleRetention: TimeInterval = 300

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

    /// Opt-in action: stops a container off the main thread. Returns nil on
    /// success or an error description. Refreshes the container list after.
    func stopContainer(id: String) async -> String? {
        guard let path = socketPath else { return "Docker is not connected." }
        let error: String? = await Task.detached(priority: .userInitiated) {
            do {
                try DockerClient(socketPath: path).stopContainer(id: id)
                return nil
            } catch {
                return String(describing: error)
            }
        }.value
        if error == nil, let client { refreshContainers(using: client) }
        return error
    }

    /// Opt-in action: pause or resume a container off the main thread.
    /// Returns nil on success or an error description.
    func setContainerPaused(id: String, paused: Bool) async -> String? {
        guard let path = socketPath else { return "Docker is not connected." }
        let error: String? = await Task.detached(priority: .userInitiated) {
            do {
                let client = DockerClient(socketPath: path)
                if paused {
                    try client.pauseContainer(id: id)
                } else {
                    try client.unpauseContainer(id: id)
                }
                return nil
            } catch {
                return String(describing: error)
            }
        }.value
        if error == nil, let client { refreshContainers(using: client) }
        return error
    }

    /// Refreshes the container list immediately (e.g. after an action).
    func refreshNow() {
        if let client { refreshContainers(using: client) }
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
            let now = ProcessInfo.processInfo.systemUptime
            if vmMemoryLimitBytes == nil || now - lastInfoRefresh >= 60 {
                if let total = try? client.memoryTotalBytes() {
                    vmMemoryLimitBytes = total
                    lastInfoRefresh = now
                }
            }
            // Paused containers stay in the list (so they can be resumed) but
            // their stats streams are closed.
            let streamingIDs = Set(list.filter { $0.state != "paused" }.map(\.id))

            for (id, stream) in streams where !streamingIDs.contains(id) {
                stream.stop()
                streams[id] = nil
                statsByContainerID[id] = nil
                cpuSamples[id] = nil
            }
            for container in list where container.state != "paused" && streams[container.id] == nil {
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

        let now = ProcessInfo.processInfo.systemUptime
        var samples = cpuSamples[stats.containerID] ?? []
        samples.append(CPUSample(time: now, cpuPercent: stats.cpuPercent))
        samples.removeAll { $0.time < now - sampleRetention }
        cpuSamples[stats.containerID] = samples
    }

    /// Mean CPU% over the trailing 60 s of stream samples (one core = 100%).
    private func averageCPU(for id: String, at now: TimeInterval) -> Double {
        guard let samples = cpuSamples[id] else { return 0 }
        let recent = samples.filter { $0.time >= now - averageWindow }
        guard !recent.isEmpty else { return 0 }
        return recent.reduce(0.0) { $0 + $1.cpuPercent } / Double(recent.count)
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
        cpuSamples = [:]
        onUpdate?()
    }

    /// VM memory limit vs in-VM container usage, when the engine answered `/info`.
    func memorySummary() -> DockerMemorySummary? {
        guard available, let limit = vmMemoryLimitBytes, limit > 0 else { return nil }
        let used = containers.reduce(UInt64(0)) { $0 &+ (statsByContainerID[$1.id]?.memoryBytes ?? 0) }
        return DockerMemorySummary(limitBytes: limit, containersUsedBytes: used)
    }

    /// Container rows for the Docker culprit group, sorted by CPU then memory.
    /// CPU uses the same trailing 1-minute average as host rows (100% = one core).
    func culpritChildren() -> [CulpritChild] {
        let now = ProcessInfo.processInfo.systemUptime
        return containers.map { info in
            let stats = statsByContainerID[info.id]
            return CulpritChild(
                id: info.id,
                name: info.displayName,
                cpuPercent: averageCPU(for: info.id, at: now),
                memoryBytes: stats?.memoryBytes ?? 0,
                isPaused: info.state == "paused"
            )
        }
        .sorted { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
            return lhs.memoryBytes > rhs.memoryBytes
        }
    }
}
