import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// A small Unix-socket transport for JSON lines. It uses POSIX calls only, so
// the CLI, the app and the tests share it on macOS and Linux.

public enum ControlSocketError: Error, CustomStringConvertible, Equatable {
    case notRunning(String)
    case alreadyRunning(String)
    case pathTooLong(String)
    case io(String)
    case timeout
    case badMessage(String)

    public var description: String {
        switch self {
        case .notRunning(let path):
            return "Annotate is not running. Open Annotate.app and try again. (No app listens on \(path).)"
        case .alreadyRunning(let path): return "Another Annotate app already listens on \(path)."
        case .pathTooLong(let path): return "The socket path is too long: \(path)"
        case .io(let what): return "Socket error: \(what)"
        case .timeout: return "Annotate did not answer in time."
        case .badMessage(let what): return "Bad control message: \(what)"
        }
    }
}

enum POSIXSocket {
    /// Largest line that the server accepts: 8 MB. A long `draw` stays far below it.
    static let maxLine = 8 << 20

    static func make() throws -> Int32 {
        #if canImport(Darwin)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else { throw ControlSocketError.io("socket: \(errnoText())") }
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return fd
    }

    static func withAddress<R>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> R) throws -> R {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw ControlSocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        return try withUnsafePointer(to: &addr) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    static func connect(path: String) throws -> Int32 {
        let fd = try make()
        let result = try withAddress(path) { addr, len in
            #if canImport(Darwin)
            Darwin.connect(fd, addr, len)
            #else
            Glibc.connect(fd, addr, len)
            #endif
        }
        guard result == 0 else {
            close(fd)
            throw ControlSocketError.notRunning(path)
        }
        return fd
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard var p = raw.baseAddress else { return }
            var left = raw.count
            while left > 0 {
                #if canImport(Darwin)
                let n = write(fd, p, left)
                #else
                let n = send(fd, p, left, Int32(MSG_NOSIGNAL))
                #endif
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ControlSocketError.io("write: \(errnoText())")
                }
                left -= n
                p = p.advanced(by: n)
            }
        }
    }

    /// Reads bytes up to a newline. Returns nil at end of stream with no data.
    /// `buffer` keeps bytes after the newline for the next call.
    static func readLine(_ fd: Int32, buffer: inout [UInt8], timeoutMs: Int32 = -1) throws -> Data? {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<nl])
                buffer.removeSubrange(...nl)
                return line
            }
            if buffer.count > maxLine { throw ControlSocketError.badMessage("line longer than \(maxLine) bytes") }
            if timeoutMs >= 0 {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, timeoutMs)
                if ready == 0 { throw ControlSocketError.timeout }
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw ControlSocketError.io("poll: \(errnoText())")
                }
            }
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw ControlSocketError.io("read: \(errnoText())")
            }
            if n == 0 {
                if buffer.isEmpty { return nil }
                let line = Data(buffer)
                buffer.removeAll()
                return line
            }
            buffer.append(contentsOf: chunk[..<n])
        }
    }

    static func errnoText() -> String { String(cString: strerror(errno)) }
}

/// Sends one request and waits for one response.
public struct ControlClient: Sendable {
    public var path: URL
    public var timeoutMs: Int32

    public init(path: URL = ControlPaths.socketURL(), timeoutMs: Int32 = 10_000) {
        self.path = path
        self.timeoutMs = timeoutMs
    }

    public func send(_ request: ControlRequest) throws -> ControlResponse {
        let fd = try POSIXSocket.connect(path: path.path)
        defer { close(fd) }
        var line = try AnnotateJSON.encoder(pretty: false).encode(request)
        line.append(0x0A)
        try POSIXSocket.writeAll(fd, line)
        var buffer: [UInt8] = []
        guard let reply = try POSIXSocket.readLine(fd, buffer: &buffer, timeoutMs: timeoutMs) else {
            throw ControlSocketError.badMessage("the app closed the connection")
        }
        do {
            return try AnnotateJSON.decoder().decode(ControlResponse.self, from: reply)
        } catch {
            throw ControlSocketError.badMessage(String(decoding: reply.prefix(200), as: UTF8.self))
        }
    }

    /// True when an app listens on the socket.
    public var isServerRunning: Bool {
        guard let fd = try? POSIXSocket.connect(path: path.path) else { return false }
        close(fd)
        return true
    }
}

/// Listens on a Unix socket and answers JSON lines.
///
/// Each connection gets its own thread. The handler is async, so the app can
/// hop to the main actor. Requests on one connection run in order.
public final class ControlServer: @unchecked Sendable {
    public typealias Handler = @Sendable (ControlRequest) async -> ControlResponse

    public let path: URL
    private let handler: Handler
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false

    public init(path: URL = ControlPaths.socketURL(), handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    deinit { stop() }

    /// Binds the socket and starts to accept connections.
    /// Removes a stale socket file. Fails when another server answers on it.
    public func start() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: path.path) {
            if ControlClient(path: path).isServerRunning { throw ControlSocketError.alreadyRunning(path.path) }
            unlink(path.path)
        }
        let fd = try POSIXSocket.make()
        let bound = try POSIXSocket.withAddress(path.path) { addr, len in bind(fd, addr, len) }
        guard bound == 0 else {
            let text = POSIXSocket.errnoText()
            close(fd)
            throw ControlSocketError.io("bind \(path.path): \(text)")
        }
        chmod(path.path, 0o600)
        guard listen(fd, 16) == 0 else {
            let text = POSIXSocket.errnoText()
            close(fd)
            throw ControlSocketError.io("listen: \(text)")
        }
        lock.lock()
        listenFD = fd
        running = true
        lock.unlock()
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "Annotate control accept"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func stop() {
        lock.lock()
        let fd = listenFD
        let wasRunning = running
        running = false
        listenFD = -1
        lock.unlock()
        guard wasRunning else { return }
        shutdown(fd, Int32(SHUT_RDWR))
        close(fd)
        unlink(path.path)
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func acceptLoop(_ fd: Int32) {
        while isRunning {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            #if canImport(Darwin)
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            #endif
            let thread = Thread { [weak self] in
                self?.serve(client)
                close(client)
            }
            thread.name = "Annotate control client"
            thread.qualityOfService = .userInteractive
            thread.start()
        }
    }

    private func serve(_ fd: Int32) {
        var buffer: [UInt8] = []
        let decoder = AnnotateJSON.decoder()
        let encoder = AnnotateJSON.encoder(pretty: false)
        while true {
            let line: Data
            do {
                guard let l = try POSIXSocket.readLine(fd, buffer: &buffer) else { return }
                line = l
            } catch {
                return
            }
            if line.isEmpty { continue }
            let response: ControlResponse
            if let request = try? decoder.decode(ControlRequest.self, from: line) {
                response = run(request)
            } else {
                response = .failure(Self.requestID(in: line), "Cannot read the request. Send one JSON object per line.")
            }
            guard var out = try? encoder.encode(response) else { return }
            out.append(0x0A)
            do { try POSIXSocket.writeAll(fd, out) } catch { return }
        }
    }

    /// Runs the async handler and waits for it on this connection thread.
    private func run(_ request: ControlRequest) -> ControlResponse {
        final class Box: @unchecked Sendable { var value: ControlResponse? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let handler = self.handler
        Task {
            box.value = await handler(request)
            done.signal()
        }
        done.wait()
        return box.value ?? .failure(request.id, "No response")
    }

    private static func requestID(in line: Data) -> Int {
        struct OnlyID: Decodable { var id: Int? }
        return (try? JSONDecoder().decode(OnlyID.self, from: line))?.id ?? 0
    }
}
