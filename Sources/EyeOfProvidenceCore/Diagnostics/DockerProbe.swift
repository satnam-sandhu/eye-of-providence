import Foundation

public struct DockerProbeContainer: Sendable, Codable {
    public let id: String
    public let name: String
    public let image: String
    public let composeProject: String?
    public let stats: DockerContainerStats?

    public init(id: String, name: String, image: String, composeProject: String?, stats: DockerContainerStats?) {
        self.id = id
        self.name = name
        self.image = image
        self.composeProject = composeProject
        self.stats = stats
    }
}

/// `eye-probe --docker`: live container list plus one stats reading per
/// running container, collected through the same Engine API client the app uses.
public struct DockerProbe: Sendable, Codable {
    public let socketPath: String?
    public let engineLabel: String?
    public let containers: [DockerProbeContainer]
    public let error: String?

    public init(socketPath: String?, engineLabel: String?, containers: [DockerProbeContainer], error: String?) {
        self.socketPath = socketPath
        self.engineLabel = engineLabel
        self.containers = containers
        self.error = error
    }

    public static func collect(waitSeconds: TimeInterval = 2.5) -> DockerProbe {
        guard let socketPath = DockerSocketLocator.discover() else {
            return DockerProbe(socketPath: nil, engineLabel: nil, containers: [], error: nil)
        }
        let label = DockerSocketLocator.engineLabel(forSocketPath: socketPath)
        let client = DockerClient(socketPath: socketPath)
        do {
            let infos = try client.listContainers()

            let box = StatsBox()
            let queue = DispatchQueue(label: "eyeofprovidence.probe.docker", qos: .userInitiated)
            var streams: [DockerStatsStream] = []
            for info in infos {
                let stream = DockerStatsStream(
                    socketPath: socketPath,
                    containerID: info.id,
                    callbackQueue: queue,
                    onStats: { stats in box.set(stats) }
                )
                streams.append(stream)
                stream.start()
            }

            Thread.sleep(forTimeInterval: waitSeconds)
            for stream in streams { stream.stop() }

            let collected = box.snapshot()

            let rows = infos.map { info in
                DockerProbeContainer(
                    id: info.id,
                    name: info.displayName,
                    image: info.image,
                    composeProject: info.composeProject,
                    stats: collected[info.id]
                )
            }
            return DockerProbe(socketPath: socketPath, engineLabel: label, containers: rows, error: nil)
        } catch {
            return DockerProbe(
                socketPath: socketPath,
                engineLabel: label,
                containers: [],
                error: String(describing: error)
            )
        }
    }
}

private final class StatsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: DockerContainerStats] = [:]

    func set(_ stats: DockerContainerStats) {
        lock.lock()
        values[stats.containerID] = stats
        lock.unlock()
    }

    func snapshot() -> [String: DockerContainerStats] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
