import Darwin
import Foundation

private enum HTTPParseError: Error {
    case badRequest
    case tooLarge
    case unsupportedTransferEncoding
}

private final class MCPHTTPRequestParser {
    private var buffer = Data()
    private let maxHeaderBytes = 16_384
    private let maxBodyBytes: Int

    init(maxBodyBytes: Int = 1_048_576) { self.maxBodyBytes = maxBodyBytes }

    func append(_ data: Data) throws -> MCPHTTPRequest? {
        buffer.append(data)
        guard buffer.count <= maxHeaderBytes + maxBodyBytes else { throw HTTPParseError.tooLarge }
        guard let delimiter = buffer.range(of: Data([13, 10, 13, 10])) else {
            guard buffer.count <= maxHeaderBytes else { throw HTTPParseError.tooLarge }
            return nil
        }
        let headerLength = buffer.distance(from: buffer.startIndex, to: delimiter.lowerBound)
        guard headerLength <= maxHeaderBytes,
              let headerText = String(data: buffer[..<delimiter.lowerBound], encoding: .utf8) else { throw HTTPParseError.badRequest }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { throw HTTPParseError.badRequest }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { throw HTTPParseError.badRequest }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw HTTPParseError.badRequest }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(" ") else { throw HTTPParseError.badRequest }
            if let old = headers[name], old != value { throw HTTPParseError.badRequest }
            headers[name] = value
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            throw HTTPParseError.unsupportedTransferEncoding
        }
        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength), parsed >= 0 else { throw HTTPParseError.badRequest }
            contentLength = parsed
        } else {
            contentLength = 0
        }
        guard contentLength <= maxBodyBytes else { throw HTTPParseError.tooLarge }
        let bodyStart = buffer.distance(from: buffer.startIndex, to: delimiter.upperBound)
        guard buffer.count >= bodyStart + contentLength else { return nil }
        let bodyRange = buffer.index(buffer.startIndex, offsetBy: bodyStart)..<buffer.index(buffer.startIndex, offsetBy: bodyStart + contentLength)
        let body = Data(buffer[bodyRange])
        let rawTarget = String(parts[1])
        let path = URLComponents(string: rawTarget)?.path ?? rawTarget
        return MCPHTTPRequest(method: String(parts[0]), path: path, headers: headers, body: body)
    }
}

public actor MCPBootstrap {
    private var listener: LoopbackListener?
    private var actualPort: UInt16?

    public init() {}

    public func start(port: UInt16, registry: MCPConnectionRegistry) async throws {
        guard listener == nil else { return }
        guard port > 0 else { throw MCPServerError.invalidPort }
        let candidate = LoopbackListener(port: port, registry: registry)
        try candidate.start()
        listener = candidate
        actualPort = port
    }

    public func stop() async {
        listener?.stop()
        listener = nil
        actualPort = nil
    }

    public func port() -> UInt16? { actualPort }
}

public enum MCPServerError: Error, Equatable, LocalizedError, Sendable {
    case invalidPort

    public var errorDescription: String? {
        switch self {
        case .invalidPort: "The selected MCP port is invalid."
        }
    }
}

private final class LoopbackListener: @unchecked Sendable {
    private let lock = NSLock()
    private let port: UInt16
    private let registry: MCPConnectionRegistry
    private let acceptQueue = DispatchQueue(label: "agentcua.mcp.accept", qos: .userInitiated)
    private let connectionSlots = DispatchSemaphore(value: 24)
    private var socketFD: Int32 = -1

    init(port: UInt16, registry: MCPConnectionRegistry) {
        self.port = port
        self.registry = registry
    }

    func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Self.posixError() }
        var reuse: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var noSignal: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let error = Self.posixError()
            _ = Darwin.close(fd)
            throw error
        }
        guard Darwin.listen(fd, SOMAXCONN) == 0 else {
            let error = Self.posixError()
            _ = Darwin.close(fd)
            throw error
        }

        lock.lock()
        socketFD = fd
        lock.unlock()
        acceptQueue.async { [weak self] in self?.acceptLoop(fd) }
    }

    func stop() {
        lock.lock()
        let fd = socketFD
        socketFD = -1
        lock.unlock()
        guard fd >= 0 else { return }
        _ = Darwin.shutdown(fd, SHUT_RDWR)
        _ = Darwin.close(fd)
    }

    private func acceptLoop(_ listenerFD: Int32) {
        while isActive(listenerFD) {
            var peer = sockaddr_in()
            var peerLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &peer) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenerFD, $0, &peerLength)
                }
            }
            guard clientFD >= 0 else {
                if errno == EINTR { continue }
                return
            }
            connectionSlots.wait()
            DispatchQueue.global(qos: .userInitiated).async { [registry, connectionSlots] in
                defer { connectionSlots.signal() }
                MCPHTTPConnection(socketFD: clientFD, registry: registry).serve()
            }
        }
    }

    private func isActive(_ fd: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return socketFD == fd
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private final class MCPHTTPConnection: @unchecked Sendable {
    private let socketFD: Int32
    private let registry: MCPConnectionRegistry
    private let parser = MCPHTTPRequestParser()
    /// Ephemeral port the client connected from: the only reliable way to name
    /// the application that is actually driving a session.
    private let peerPort: UInt16?

    init(socketFD: Int32, registry: MCPConnectionRegistry) {
        self.socketFD = socketFD
        self.registry = registry
        self.peerPort = Self.peerPort(of: socketFD)
    }

    private static func peerPort(of socketFD: Int32) -> UInt16? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getpeername(socketFD, $0, &length)
            }
        }
        guard result == 0 else { return nil }
        return UInt16(bigEndian: address.sin_port)
    }

    func serve() {
        defer { _ = Darwin.close(socketFD) }
        var timeout = timeval(tv_sec: 12, tv_usec: 0)
        _ = Darwin.setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        _ = Darwin.setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

        while true {
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            let count = Darwin.recv(socketFD, &bytes, bytes.count, 0)
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                send(Self.errorResponse(status: 400, message: "Incomplete HTTP request."))
                return
            }
            do {
                let chunk = Data(bytes.prefix(count))
                guard let request = try parser.append(chunk) else { continue }
                let completed = DispatchSemaphore(value: 0)
                Task {
                    let response = await registry.handle(request, peerPort: peerPort)
                    send(response)
                    completed.signal()
                }
                completed.wait()
                return
            } catch HTTPParseError.tooLarge {
                send(Self.errorResponse(status: 413, message: "Request is too large."))
                return
            } catch HTTPParseError.unsupportedTransferEncoding {
                send(Self.errorResponse(status: 400, message: "Chunked request bodies are not supported."))
                return
            } catch {
                send(Self.errorResponse(status: 400, message: "Malformed HTTP request."))
                return
            }
        }
    }

    private func send(_ response: MCPHTTPResponse) {
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = "close"
        var wire = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        for (name, value) in headers.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            let safeValue = value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            wire += "\(name): \(safeValue)\r\n"
        }
        wire += "\r\n"
        var data = Data(wire.utf8)
        data.append(response.body)
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var sent = 0
            while sent < rawBuffer.count {
                let count = Darwin.send(socketFD, baseAddress.advanced(by: sent), rawBuffer.count - sent, 0)
                if count > 0 { sent += count }
                else if count < 0 && errno == EINTR { continue }
                else { break }
            }
        }
    }

    private static func errorResponse(status: Int, message: String) -> MCPHTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data()
        return MCPHTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: body)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 413: "Payload Too Large"
        case 415: "Unsupported Media Type"
        case 500: "Internal Server Error"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }
}
