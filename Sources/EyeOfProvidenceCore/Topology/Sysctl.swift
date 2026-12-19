import Foundation

/// Thin wrappers around `sysctlbyname` returning nil for unknown/missing keys.
enum Sysctl {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        if let nul = buffer.firstIndex(of: 0) {
            buffer = Array(buffer[..<nul])
        }
        return String(decoding: buffer, as: UTF8.self)
    }

    static func int(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    static func int64(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func uint64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}

/// The raw sysctl values topology parsing depends on. Injectable so tests can
/// feed recorded values from other Apple Silicon generations.
public struct SysctlValues: Sendable {
    public var strings: [String: String]
    public var ints: [String: Int]
    public var uint64s: [String: UInt64]

    public init(
        strings: [String: String] = [:],
        ints: [String: Int] = [:],
        uint64s: [String: UInt64] = [:]
    ) {
        self.strings = strings
        self.ints = ints
        self.uint64s = uint64s
    }
}
