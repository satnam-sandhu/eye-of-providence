import Darwin
import Foundation

/// Long-lived `GET /containers/{id}/stats?stream=true` connection. Runs a
/// blocking read loop on a utility queue, de-chunks and parses each JSON stats
/// document, and delivers stats on `callbackQueue`. `stop()` can be called from
/// any thread.
public final class DockerStatsStream: @unchecked Sendable {
    public let containerID: String

    private let socketPath: String
    private let queue: DispatchQueue
    private let callbackQueue: DispatchQueue
    private let onStats: @Sendable (DockerContainerStats) -> Void
    private let onEnd: @Sendable () -> Void

    private let lock = NSLock()
    private var fd: Int32 = -1
    private var stopped = false
    private var started = false

    public init(
        socketPath: String,
        containerID: String,
        callbackQueue: DispatchQueue = .main,
        onStats: @escaping @Sendable (DockerContainerStats) -> Void,
        onEnd: @escaping @Sendable () -> Void = {}
    ) {
        self.socketPath = socketPath
        self.containerID = containerID
        self.queue = DispatchQueue(label: "eyeofprovidence.docker.stream.\(containerID.prefix(12))", qos: .utility)
        self.callbackQueue = callbackQueue
        self.onStats = onStats
        self.onEnd = onEnd
    }

    public func start() {
        lock.lock()
        guard !started, !stopped else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        queue.async { [weak self] in self?.run() }
    }

    public func stop() {
        lock.lock()
        stopped = true
        let descriptor = fd
        lock.unlock()
        if descriptor >= 0 {
            shutdown(descriptor, SHUT_RDWR)
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func run() {
        let descriptor: Int32
        switch UnixSocket.connect(path: socketPath, timeout: 5) {
        case .failure:
            finish()
            return
        case .success(let connected):
            descriptor = connected
        }

        lock.lock()
        if stopped {
            lock.unlock()
            close(descriptor)
            finish()
            return
        }
        fd = descriptor
        lock.unlock()

        defer {
            close(descriptor)
            finish()
        }

        let request = "GET /containers/\(containerID)/stats?stream=true HTTP/1.1\r\n"
            + "Host: localhost\r\nAccept: application/json\r\nConnection: close\r\n\r\n"
        guard UnixSocket.sendAll(fd: descriptor, data: Data(request.utf8)) else { return }

        var headerBytes: [UInt8] = []
        var headersParsed = false
        var chunked = false
        var decoder = IncrementalChunkedDecoder()
        var extractor = JSONObjectExtractor()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)

        while !isStopped {
            let count = recv(descriptor, &buffer, buffer.count, 0)
            if count > 0 {
                let chunk = Array(buffer[0..<count])
                if !headersParsed {
                    headerBytes.append(contentsOf: chunk)
                    guard let terminator = Self.findHeaderTerminator(headerBytes) else { continue }
                    let headerText = String(decoding: headerBytes[..<terminator], as: UTF8.self)
                    let lines = headerText.components(separatedBy: "\r\n")
                    guard let statusLine = lines.first else { return }
                    let parts = statusLine.split(separator: " ")
                    guard parts.count >= 2, let status = Int(parts[1]), (200..<300).contains(status) else {
                        return
                    }
                    chunked = lines.dropFirst().contains { line in
                        let lower = line.lowercased()
                        return lower.hasPrefix("transfer-encoding:") && lower.contains("chunked")
                    }
                    headersParsed = true
                    let remainder = Array(headerBytes[(terminator + 4)...])
                    let payload = chunked ? decoder.feed(remainder) : remainder
                    emit(extractor.feed(payload))
                } else {
                    let payload = chunked ? decoder.feed(chunk) : chunk
                    emit(extractor.feed(payload))
                }
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                break
            }
        }
    }

    private func emit(_ documents: [Data]) {
        for document in documents {
            guard let stats = DockerStatsParser.parse(document) else { continue }
            if isStopped { return }
            let callback = onStats
            callbackQueue.async { callback(stats) }
        }
    }

    private func finish() {
        let callback = onEnd
        callbackQueue.async { callback() }
    }

    private static func findHeaderTerminator(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        for index in 0...(bytes.count - 4) where bytes[index] == 13 && bytes[index + 1] == 10
            && bytes[index + 2] == 13 && bytes[index + 3] == 10 {
            return index
        }
        return nil
    }
}
