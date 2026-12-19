import Darwin
import Foundation

public struct DiskSample: Sendable, Codable, Equatable {
    public let mountPath: String
    public let totalBytes: UInt64
    /// Finder-style available capacity (includes purgeable space the system can reclaim).
    public let availableBytes: UInt64
    /// Strict free capacity reported by the volume.
    public let strictFreeBytes: UInt64
    /// Docker Desktop's virtual disk image size (allocated bytes), when present.
    public let dockerImageBytes: UInt64?

    public init(
        mountPath: String,
        totalBytes: UInt64,
        availableBytes: UInt64,
        strictFreeBytes: UInt64,
        dockerImageBytes: UInt64? = nil
    ) {
        self.mountPath = mountPath
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.strictFreeBytes = strictFreeBytes
        self.dockerImageBytes = dockerImageBytes
    }
}

/// Disk capacity sampler. Per-tick work is a single `statfs` call (microseconds).
/// The two expensive fields — Finder-style available capacity (includes
/// purgeable space, ~5 ms) and Docker's disk image size — are refreshed only on
/// demand via `refreshSlowFields()` (engine start, popover open, slow timer).
public final class DiskSampler {
    private let mountPath: String
    private var cachedAvailableBytes: UInt64?
    private var cachedDockerImageBytes: UInt64?

    public init(mountPath: String = "/") {
        self.mountPath = mountPath
        refreshSlowFields()
    }

    public func refreshSlowFields() {
        cachedAvailableBytes = Self.importantAvailableBytes(mountPath: mountPath)
        cachedDockerImageBytes = Self.dockerImageSize()
    }

    public func sample() -> DiskSample {
        var stats = statfs()
        let ok = statfs(mountPath, &stats) == 0
        let blockSize = UInt64(stats.f_bsize)
        let total = ok ? UInt64(stats.f_blocks) * blockSize : 0
        let strictFree = ok ? UInt64(stats.f_bavail) * blockSize : 0
        let available = max(cachedAvailableBytes ?? 0, strictFree)

        return DiskSample(
            mountPath: mountPath,
            totalBytes: total,
            availableBytes: available,
            strictFreeBytes: strictFree,
            dockerImageBytes: cachedDockerImageBytes
        )
    }

    private static func importantAvailableBytes(mountPath: String) -> UInt64? {
        let url = URL(fileURLWithPath: mountPath)
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage
        else {
            return nil
        }
        return UInt64(max(capacity, 0))
    }

    /// Docker Desktop stores its VM disk image here. The file is sparse (its
    /// apparent size can equal the whole disk), so report the allocated size —
    /// the space it actually occupies on APFS. Other engines return nil and
    /// simply omit the Docker line from the Disk tile.
    static func dockerImageSize() -> UInt64? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appending(path: "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"),
            home.appending(path: ".docker/desktop/vms/0/data/Docker.raw"),
        ]
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        for url in candidates {
            if let values = try? url.resourceValues(forKeys: keys) {
                if let allocated = values.totalFileAllocatedSize ?? values.fileAllocatedSize, allocated > 0 {
                    return UInt64(allocated)
                }
                if let size = values.fileSize, size > 0 {
                    return UInt64(size)
                }
            }
        }
        return nil
    }
}
