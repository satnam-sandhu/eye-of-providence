import Foundation

/// How a process maps to a top-consumer row. Built outside Core (AppKit/NSWorkspace)
/// so grouping helpers into apps stays UI-layer work.
public struct ProcessIdentity: Sendable, Hashable {
    public let groupID: String
    public let displayName: String
    public let bundlePath: String?

    public init(groupID: String, displayName: String, bundlePath: String? = nil) {
        self.groupID = groupID
        self.displayName = displayName
        self.bundlePath = bundlePath
    }

    public static func fallback(name: String) -> ProcessIdentity {
        ProcessIdentity(groupID: "name:" + name, displayName: name, bundlePath: nil)
    }
}

public struct RankedCulprit: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let bundlePath: String?
    /// Sustained CPU: average over the trailing averaging window, one core = 100%.
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let processCount: Int
    /// Nested rows (containers inside the Docker VM group). Empty otherwise.
    public let children: [CulpritChild]
    public let isDockerGroup: Bool

    public init(
        id: String,
        name: String,
        bundlePath: String? = nil,
        cpuPercent: Double,
        memoryBytes: UInt64,
        processCount: Int,
        children: [CulpritChild] = [],
        isDockerGroup: Bool = false
    ) {
        self.id = id
        self.name = name
        self.bundlePath = bundlePath
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.processCount = processCount
        self.children = children
        self.isDockerGroup = isDockerGroup
    }

    /// Returns a copy with Docker children replaced.
    public func withChildren(_ children: [CulpritChild]) -> RankedCulprit {
        RankedCulprit(
            id: id,
            name: name,
            bundlePath: bundlePath,
            cpuPercent: cpuPercent,
            memoryBytes: memoryBytes,
            processCount: processCount,
            children: children,
            isDockerGroup: isDockerGroup
        )
    }
}

public extension CulpritTracker {
    /// Groups processes by identity and ranks them by physical memory
    /// footprint (the same grouping/icons as the CPU culprit list).
    static func memoryLeaders(
        processes: [ProcessSample],
        identities: [Int32: ProcessIdentity],
        limit: Int = 5
    ) -> [RankedCulprit] {
        struct Aggregate {
            var memory: UInt64 = 0
            var cpu: Double = 0
            var count = 0
            let name: String
            var bundlePath: String?
        }
        var groups: [String: Aggregate] = [:]
        for process in processes {
            let identity = identities[process.pid] ?? .fallback(name: process.name)
            var aggregate = groups[identity.groupID]
                ?? Aggregate(name: identity.displayName, bundlePath: identity.bundlePath)
            aggregate.memory &+= process.residentBytes
            aggregate.cpu += process.cpuPercent
            aggregate.count += 1
            aggregate.bundlePath = identity.bundlePath ?? aggregate.bundlePath
            groups[identity.groupID] = aggregate
        }
        return groups
            .map { id, aggregate in
                RankedCulprit(
                    id: id,
                    name: aggregate.name,
                    bundlePath: aggregate.bundlePath,
                    cpuPercent: aggregate.cpu,
                    memoryBytes: aggregate.memory,
                    processCount: aggregate.count
                )
            }
            .sorted { lhs, rhs in
                if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
                return lhs.cpuPercent > rhs.cpuPercent
            }
            .prefix(limit)
            .map { $0 }
    }
}

/// Aggregates per-process samples into groups and computes rolling sustained
/// (1-minute) CPU averages. Sorted by sustained CPU when anything is at or
/// above 2%; otherwise falls back to memory.
public final class CulpritTracker {
    private struct Sample {
        let time: TimeInterval
        let cpu: Double
        let memory: UInt64
        let name: String
        let bundlePath: String?
        let processCount: Int
    }

    public let windowSeconds: TimeInterval
    public let averageSeconds: TimeInterval
    /// Groups at or above this sustained CPU are considered "active" culprits.
    public let activeThreshold: Double

    private var series: [String: [Sample]] = [:]

    public init(
        windowSeconds: TimeInterval = 300,
        averageSeconds: TimeInterval = 60,
        activeThreshold: Double = 2.0
    ) {
        self.windowSeconds = windowSeconds
        self.averageSeconds = averageSeconds
        self.activeThreshold = activeThreshold
    }

    /// Returns all groups, ordered: active culprits by sustained CPU desc, or
    /// if none are active, by resident memory desc.
    public func update(
        at time: TimeInterval,
        processes: [ProcessSample],
        identities: [Int32: ProcessIdentity]
    ) -> [RankedCulprit] {
        struct Aggregate {
            var cpu: Double
            var memory: UInt64
            var count: Int
            var name: String
            var bundlePath: String?
        }

        var current: [String: Aggregate] = [:]
        for process in processes {
            let identity = identities[process.pid] ?? .fallback(name: process.name)
            var aggregate = current[identity.groupID]
                ?? Aggregate(
                    cpu: 0,
                    memory: 0,
                    count: 0,
                    name: identity.displayName,
                    bundlePath: identity.bundlePath
                )
            aggregate.cpu += process.cpuPercent
            aggregate.memory &+= process.residentBytes
            aggregate.count += 1
            aggregate.name = identity.displayName
            aggregate.bundlePath = identity.bundlePath ?? aggregate.bundlePath
            current[identity.groupID] = aggregate
        }

        for (id, aggregate) in current {
            var samples = series[id] ?? []
            samples.append(
                Sample(
                    time: time,
                    cpu: aggregate.cpu,
                    memory: aggregate.memory,
                    name: aggregate.name,
                    bundlePath: aggregate.bundlePath,
                    processCount: aggregate.count
                )
            )
            samples.removeAll { $0.time < time - windowSeconds }
            series[id] = samples
        }
        // Groups that vanished from this snapshot stop contributing.
        for id in series.keys where current[id] == nil {
            series[id] = nil
        }

        var ranked: [RankedCulprit] = []
        ranked.reserveCapacity(series.count)
        for (id, samples) in series {
            let recent = samples.filter { $0.time >= time - averageSeconds }
            let average = recent.isEmpty ? 0 : recent.reduce(0.0) { $0 + $1.cpu } / Double(recent.count)
            guard let last = samples.last else { continue }
            ranked.append(
                RankedCulprit(
                    id: id,
                    name: last.name,
                    bundlePath: last.bundlePath,
                    cpuPercent: average,
                    memoryBytes: last.memory,
                    processCount: last.processCount
                )
            )
        }

        let active = ranked
            .filter { $0.cpuPercent >= activeThreshold }
            .sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.memoryBytes > rhs.memoryBytes
            }
        if !active.isEmpty { return active }

        return ranked.sorted { lhs, rhs in
            if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
            return lhs.cpuPercent > rhs.cpuPercent
        }
    }

    public func reset() {
        series.removeAll()
    }
}
