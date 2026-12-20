import Darwin
import Foundation

public enum UnixHTTPError: Error, CustomStringConvertible, Equatable {
    case connectFailed(String, Int32)
    case writeFailed
    case badResponse
    case timeout
    case status(Int)

    public var description: String {
        switch self {
        case .connectFailed(let path, let code): return "connect(\(path)) failed: errno \(code)"
        case .writeFailed: return "socket write failed"
        case .badResponse: return "malformed HTTP response"
        case .timeout: return "request timed out"
        case .status(let code): return "HTTP status \(code)"
        }
    }
}

enum UnixSocket {
    /// Opens a blocking AF_UNIX stream socket with receive/send timeouts.
    static func connect(path: String, timeout: TimeInterval) -> Result<Int32, UnixHTTPError> {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(.connectFailed(path, errno)) }

        var tv = timeval(tv_sec: Int(max(1, timeout)), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let pathBytes = Array(path.utf8)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count < pathCapacity else {
            close(fd)
            return .failure(.connectFailed(path, ENAMETOOLONG))
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + pathBytes.count + 1)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, length)
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            return .failure(.connectFailed(path, code))
        }
        return .success(fd)
    }

    static func sendAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            var offset = 0
            while offset < data.count {
                let sent = Darwin.send(fd, base + offset, data.count - offset, 0)
                if sent > 0 {
                    offset += sent
                } else if sent < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}

/// Incremental HTTP/1.1 chunked transfer decoder (for streaming stats).
struct IncrementalChunkedDecoder {
    private var buffer: [UInt8] = []
    private var remaining = 0
    private var awaitingChunkTerminator = false
    private(set) var finished = false

    mutating func feed(_ bytes: [UInt8]) -> [UInt8] {
        guard !finished else { return [] }
        buffer.append(contentsOf: bytes)
        var output: [UInt8] = []

        while true {
            if awaitingChunkTerminator {
                guard buffer.count >= 2 else { break }
                buffer.removeFirst(2) // CRLF after chunk data
                awaitingChunkTerminator = false
                continue
            }
            if remaining > 0 {
                guard !buffer.isEmpty else { break }
                let take = min(remaining, buffer.count)
                output.append(contentsOf: buffer.prefix(take))
                buffer.removeFirst(take)
                remaining -= take
                if remaining == 0 { awaitingChunkTerminator = true }
                continue
            }
            // Read a chunk-size line.
            guard let crlf = Self.findCRLF(buffer) else { break }
            let line = String(decoding: buffer[..<crlf], as: UTF8.self)
            buffer.removeFirst(crlf + 2)
            let sizeText = line.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let size = Int(sizeText, radix: 16) else {
                finished = true
                break
            }
            if size == 0 {
                finished = true
                // Consume the final CRLF (and optional trailers) opportunistically.
                buffer.removeAll(keepingCapacity: false)
                break
            }
            remaining = size
        }
        return output
    }

    private static func findCRLF(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 2 else { return nil }
        for index in 0..<(bytes.count - 1) where bytes[index] == 13 && bytes[index + 1] == 10 {
            return index
        }
        return nil
    }
}

/// Extracts complete top-level JSON objects from a byte stream.
struct JSONObjectExtractor {
    private var buffer: [UInt8] = []
    private var depth = 0
    private var inString = false
    private var escaping = false

    mutating func feed(_ bytes: [UInt8]) -> [Data] {
        var objects: [Data] = []
        for byte in bytes {
            if depth == 0 {
                if byte == 0x7B { // '{'
                    buffer.removeAll(keepingCapacity: true)
                    buffer.append(byte)
                    depth = 1
                }
                continue
            }
            buffer.append(byte)
            if inString {
                if escaping {
                    escaping = false
                } else if byte == 0x5C {
                    escaping = true
                } else if byte == 0x22 {
                    inString = false
                }
            } else {
                switch byte {
                case 0x22: inString = true
                case 0x7B: depth += 1
                case 0x7D:
                    depth -= 1
                    if depth == 0 {
                        objects.append(Data(buffer))
                        buffer.removeAll(keepingCapacity: true)
                    }
                default: break
                }
            }
        }
        return objects
    }
}

/// Minimal one-shot HTTP/1.1 GET client over a Unix domain socket.
public final class UnixHTTPClient {
    public let socketPath: String

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    public static func canConnect(path: String, timeout: TimeInterval = 1.0) -> Bool {
        switch UnixSocket.connect(path: path, timeout: timeout) {
        case .success(let fd):
            close(fd)
            return true
        case .failure:
            return false
        }
    }

    /// Performs a GET and returns the decoded response body (handles
    /// Content-Length, chunked transfer encoding, and read-until-close).
    public func get(_ path: String, timeout: TimeInterval = 10) throws -> Data {
        try send(method: "GET", path: path, timeout: timeout)
    }

    /// POST with an empty body (used for opt-in container actions such as stop).
    public func post(_ path: String, timeout: TimeInterval = 15) throws -> Data {
        try send(method: "POST", path: path, timeout: timeout)
    }

    private func send(method: String, path: String, timeout: TimeInterval) throws -> Data {
        let fd: Int32
        switch UnixSocket.connect(path: socketPath, timeout: timeout) {
        case .failure(let error):
            throw error
        case .success(let descriptor):
            fd = descriptor
        }
        defer { close(fd) }

        let request = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        guard UnixSocket.sendAll(fd: fd, data: Data(request.utf8)) else {
            throw UnixHTTPError.writeFailed
        }

        var raw: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = recv(fd, &buffer, buffer.count, 0)
            if count > 0 {
                raw.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { throw UnixHTTPError.timeout }
                break
            }
        }
        return try Self.parseOneShotResponse(raw)
    }

    static func parseOneShotResponse(_ raw: [UInt8]) throws -> Data {
        guard let headerEnd = findHeaderTerminator(raw) else { throw UnixHTTPError.badResponse }
        let headerText = String(decoding: raw[..<headerEnd], as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { throw UnixHTTPError.badResponse }
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let status = Int(parts[1]) else { throw UnixHTTPError.badResponse }
        guard (200..<300).contains(status) else { throw UnixHTTPError.status(status) }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let body = Array(raw[(headerEnd + 4)...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            var decoder = IncrementalChunkedDecoder()
            return Data(decoder.feed(body))
        }
        if let lengthText = headers["content-length"], let length = Int(lengthText) {
            return Data(body.prefix(max(0, length)))
        }
        return Data(body)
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
