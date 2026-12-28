import Foundation
import Darwin

public struct IPCRequest: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case start
        case stop
        case status
    }

    public var action: Action
    public var options: RecordingOptions?

    public init(action: Action, options: RecordingOptions? = nil) {
        self.action = action
        self.options = options
    }
}

public struct IPCResponse: Codable, Sendable {
    public var ok: Bool
    public var message: String
    public var state: RecorderState?
    public var outputPath: String?
    public var warning: String?

    public init(
        ok: Bool,
        message: String,
        state: RecorderState? = nil,
        outputPath: String? = nil,
        warning: String? = nil
    ) {
        self.ok = ok
        self.message = message
        self.state = state
        self.outputPath = outputPath
        self.warning = warning
    }
}

public enum IPCError: LocalizedError {
    case socketPathTooLong
    case connectFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong:
            return "la ruta del socket IPC supera el límite de macOS."
        case .connectFailed(let code):
            return "no se pudo conectar al servidor de barra superior (errno \(code))."
        case .bindFailed(let code):
            return "no se pudo abrir el socket de control (errno \(code))."
        case .listenFailed(let code):
            return "no se pudo escuchar en el socket de control (errno \(code))."
        case .invalidResponse:
            return "respuesta IPC inválida."
        }
    }
}

public final class IPCClient {
    public let socketPath: String

    public init(socketPath: String = RuntimePaths.controlSocketPath) {
        self.socketPath = socketPath
    }

    public func isServerReachable() -> Bool {
        guard FileManager.default.fileExists(atPath: socketPath) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        defer { close(fd) }
        guard var addr = makeUnixAddress(path: socketPath) else { return false }
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return res == 0
    }

    public func send(_ request: IPCRequest) throws -> IPCResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCError.connectFailed(errno) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        defer { close(fd) }

        guard var addr = makeUnixAddress(path: socketPath) else {
            throw IPCError.socketPathTooLong
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            throw IPCError.connectFailed(errno)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var payload = try encoder.encode(request)
        payload.append(0x0A) // newline delimiter

        try writeAll(fd: fd, data: payload)
        shutdown(fd, SHUT_WR)

        let responseData = readAll(fd: fd)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let response = try? decoder.decode(IPCResponse.self, from: responseData) else {
            throw IPCError.invalidResponse
        }
        return response
    }
}

public final class IPCServer {
    public let socketPath: String
    private var serverFD: Int32 = -1
    private let acceptQueue = DispatchQueue(label: "cl.simon.rec-ableton.ipc.accept")
    private var acceptSource: DispatchSourceRead?
    private let handler: @Sendable (IPCRequest) async -> IPCResponse

    public init(
        socketPath: String = RuntimePaths.controlSocketPath,
        handler: @escaping @Sendable (IPCRequest) async -> IPCResponse
    ) {
        self.socketPath = socketPath
        self.handler = handler
    }

    public func start() throws {
        let url = URL(fileURLWithPath: socketPath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCError.bindFailed(errno) }

        guard var addr = makeUnixAddress(path: socketPath) else {
            close(fd)
            throw IPCError.socketPathTooLong
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            let err = errno
            close(fd)
            throw IPCError.bindFailed(err)
        }

        chmod(socketPath, 0o600)

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            throw IPCError.listenFailed(err)
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        self.serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingClients()
        }
        source.setCancelHandler { [weak self] in
            if let sfd = self?.serverFD, sfd >= 0 {
                close(sfd)
                self?.serverFD = -1
            }
            if let path = self?.socketPath {
                unlink(path)
            }
        }
        self.acceptSource = source
        source.resume()
    }

    public func stop() {
        acceptSource?.cancel()
        acceptSource = nil
    }

    private func acceptPendingClients() {
        guard serverFD >= 0 else { return }
        while true {
            let clientFD = accept(serverFD, nil, nil)
            if clientFD < 0 {
                break
            }
            let clientFlags = fcntl(clientFD, F_GETFL, 0)
            if clientFlags >= 0 {
                _ = fcntl(clientFD, F_SETFL, clientFlags & ~O_NONBLOCK)
            }
            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            let requestHandler = self.handler
            Task.detached {
                defer { close(clientFD) }
                let raw = readLineOrAll(fd: clientFD)
                guard !raw.isEmpty else { return }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let request: IPCRequest
                do {
                    request = try decoder.decode(IPCRequest.self, from: raw)
                } catch {
                    let errResp = IPCResponse(ok: false, message: "solicitud IPC inválida")
                    sendResponse(fd: clientFD, response: errResp)
                    return
                }

                let result = await requestHandler(request)
                sendResponse(fd: clientFD, response: result)
            }
        }
    }

    deinit {
        stop()
    }
}

private func sendResponse(fd: Int32, response: IPCResponse) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    if var data = try? encoder.encode(response) {
        data.append(0x0A)
        try? writeAll(fd: fd, data: data)
    }
}

private func makeUnixAddress(path: String) -> sockaddr_un? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let utf8 = path.utf8CString
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard utf8.count <= maxLen else { return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
        for (i, byte) in utf8.enumerated() {
            rawBuf[i] = UInt8(bitPattern: byte)
        }
    }
    return addr
}

private func writeAll(fd: Int32, data: Data) throws {
    try data.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { return }
        var written = 0
        while written < rawBuf.count {
            let n = write(fd, base.advanced(by: written), rawBuf.count - written)
            if n <= 0 {
                if errno == EINTR { continue }
                throw IPCError.connectFailed(errno)
            }
            written += n
        }
    }
}

private func readAll(fd: Int32) -> Data {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = read(fd, &buffer, buffer.count)
        if n > 0 {
            result.append(buffer, count: n)
        } else if n == 0 {
            break
        } else if errno == EINTR {
            continue
        } else {
            break
        }
    }
    return result
}

private func readLineOrAll(fd: Int32) -> Data {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = read(fd, &buffer, buffer.count)
        if n > 0 {
            result.append(buffer, count: n)
            if buffer[0..<n].contains(0x0A) {
                break
            }
        } else if n == 0 {
            break
        } else if errno == EINTR {
            continue
        } else {
            break
        }
    }
    return result
}
