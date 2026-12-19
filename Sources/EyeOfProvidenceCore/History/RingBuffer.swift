import Foundation

public struct TimedValue: Sendable, Equatable, Codable {
    public let time: TimeInterval
    public let value: Double

    public init(time: TimeInterval, value: Double) {
        self.time = time
        self.value = value
    }
}

extension RingBuffer: Sendable where Element: Sendable {}

/// Fixed-capacity FIFO that overwrites the oldest element once full.
/// O(1) append, no reallocation after warm-up.
public struct RingBuffer<Element> {
    public let capacity: Int
    private var storage: [Element] = []
    private var head = 0

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        self.storage.reserveCapacity(self.capacity)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
    public var isFull: Bool { storage.count == capacity }

    public mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[head] = element
            head = (head + 1) % capacity
        }
    }

    /// Elements in insertion order (oldest first).
    public var elements: [Element] {
        if storage.count < capacity { return storage }
        return Array(storage[head...]) + Array(storage[..<head])
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }
}
