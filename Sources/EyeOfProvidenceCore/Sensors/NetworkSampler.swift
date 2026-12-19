import Darwin
import Foundation

public struct NetworkSample: Sendable, Codable, Equatable {
    public let receivedBytesPerSecond: Double
    public let sentBytesPerSecond: Double
    public let totalReceivedBytes: UInt64
    public let totalSentBytes: UInt64

    public init(
        receivedBytesPerSecond: Double,
        sentBytesPerSecond: Double,
        totalReceivedBytes: UInt64,
        totalSentBytes: UInt64
    ) {
        self.receivedBytesPerSecond = receivedBytesPerSecond
        self.sentBytesPerSecond = sentBytesPerSecond
        self.totalReceivedBytes = totalReceivedBytes
        self.totalSentBytes = totalSentBytes
    }
}

/// Host network throughput from 64-bit interface counters (`NET_RT_IFLIST2`),
/// summing every interface that is up and not loopback.
public final class NetworkSampler {
    private var previousCounters: (rx: UInt64, tx: UInt64)?
    private var previousTimeNs: UInt64 = 0

    public init() {
        prime()
    }

    public func prime() {
        if let counters = Self.readCounters() {
            previousCounters = counters
            previousTimeNs = MonotonicClock.nowNs()
        }
    }

    /// Returns nil until a previous counter snapshot exists.
    public func sample() -> NetworkSample? {
        guard let current = Self.readCounters() else { return nil }
        let now = MonotonicClock.nowNs()
        defer {
            previousCounters = current
            previousTimeNs = now
        }
        guard let previous = previousCounters, now > previousTimeNs else { return nil }
        let seconds = Double(now - previousTimeNs) / 1_000_000_000.0
        let rxDelta = current.rx >= previous.rx ? current.rx - previous.rx : 0
        let txDelta = current.tx >= previous.tx ? current.tx - previous.tx : 0
        return NetworkSample(
            receivedBytesPerSecond: Double(rxDelta) / seconds,
            sentBytesPerSecond: Double(txDelta) / seconds,
            totalReceivedBytes: current.rx,
            totalSentBytes: current.tx
        )
    }

    static func readCounters() -> (rx: UInt64, tx: UInt64)? {
        // CTL_NET, PF_ROUTE, protocol 0, family 0, NET_RT_IFLIST2 (6)
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, 6, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return nil }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            let headerSize = MemoryLayout<if_msghdr>.size
            while offset + headerSize <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0 else { break }
                if header.ifm_type == 0x12, offset + MemoryLayout<if_msghdr2>.size <= length { // RTM_IFINFO2
                    let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let flags = Int32(info.ifm_flags)
                    if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 {
                        rx &+= info.ifm_data.ifi_ibytes
                        tx &+= info.ifm_data.ifi_obytes
                    }
                }
                offset += messageLength
            }
        }
        return (rx, tx)
    }
}
