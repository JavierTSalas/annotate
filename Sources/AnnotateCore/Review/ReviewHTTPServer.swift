import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A small HTTP/1.1 server for `ReviewServer`. It listens on 127.0.0.1 only,
/// so nothing outside this computer can reach it. One thread for each
/// connection; each connection serves one request.
public final class ReviewHTTPServer: @unchecked Sendable {
    public enum ServerError: Error, CustomStringConvertible {
        case socket(String)
        public var description: String {
            switch self { case .socket(let s): return s }
        }
    }

    public let port: Int
    private let routes: ReviewServer
    private let fd: Int32

    /// Binds 127.0.0.1. Port 0 takes a free port; read it from `port`.
    public init(root: URL, port: Int = 0) throws {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw ServerError.socket("socket() failed: errno \(errno)") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            close(fd)
            throw ServerError.socket("Port \(port) on 127.0.0.1 is not free (errno \(errno)).")
        }
        guard listen(fd, 64) == 0 else {
            close(fd)
            throw ServerError.socket("listen() failed: errno \(errno)")
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        self.fd = fd
        self.port = Int(UInt16(bigEndian: actual.sin_port))
        self.routes = ReviewServer(root: root, port: self.port)
    }

    public var baseURL: String { "http://127.0.0.1:\(port)" }

    /// Accepts connections on a background thread and returns at once.
    public func start() {
        let thread = Thread { [self] in self.acceptLoop() }
        thread.start()
    }

    /// Accepts connections on this thread. It does not return.
    public func run() -> Never {
        acceptLoop()
        exit(0)
    }

    private func acceptLoop() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            var one: Int32 = 1
            #if canImport(Darwin)
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            #else
            _ = one
            #endif
            let routes = self.routes
            Thread.detachNewThread { ReviewHTTPServer.serve(client, routes) }
        }
    }

    private static func serve(_ client: Int32, _ routes: ReviewServer) {
        defer { close(client) }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        guard let head = readHead(client), let request = parse(head) else {
            _ = write(client, Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        let response = routes.respond(request)
        var text = "HTTP/1.1 \(response.status) \(reason(response.status))\r\n"
        for (k, v) in response.headers { text += "\(k): \(v)\r\n" }
        text += "Content-Length: \(response.contentLength)\r\nConnection: close\r\n"
        text += "X-Content-Type-Options: nosniff\r\n\r\n"
        guard write(client, Data(text.utf8)), request.method != "HEAD" else { return }

        switch response.body {
        case .data(let data):
            _ = write(client, data)
        case .file(let url, let offset, let length):
            guard let handle = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? handle.close() }
            do { try handle.seek(toOffset: offset) } catch { return }
            var left = length
            while left > 0 {
                let chunk = handle.readData(ofLength: Int(min(left, 256 * 1024)))
                if chunk.isEmpty || !write(client, chunk) { return }
                left -= UInt64(chunk.count)
            }
        }
    }

    private static func readHead(_ fd: Int32) -> String? {
        var buffer = [UInt8]()
        var byte = [UInt8](repeating: 0, count: 4096)
        while buffer.count < 65_536 {
            let n = recv(fd, &byte, byte.count, 0)
            if n <= 0 { return nil }
            buffer += byte[0..<n]
            if let end = find(buffer, [13, 10, 13, 10]) { return String(decoding: buffer[0..<end], as: UTF8.self) }
        }
        return nil
    }

    private static func find(_ hay: [UInt8], _ needle: [UInt8]) -> Int? {
        guard hay.count >= needle.count else { return nil }
        for i in 0...(hay.count - needle.count) where Array(hay[i..<(i + needle.count)]) == needle { return i }
        return nil
    }

    static func parse(_ head: String) -> ReviewServer.Request? {
        let lines = head.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count == 3 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return ReviewServer.Request(method: String(first[0]), target: String(first[1]), headers: headers)
    }

    private static func write(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                #if canImport(Glibc)
                let n = send(fd, p, left, Int32(MSG_NOSIGNAL))
                #else
                let n = send(fd, p, left, 0)
                #endif
                if n <= 0 { return false }
                p += n
                left -= n
            }
            return true
        }
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 416: return "Range Not Satisfiable"
        default: return "Error"
        }
    }
}
