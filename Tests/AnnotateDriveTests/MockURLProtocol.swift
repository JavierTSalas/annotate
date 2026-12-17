import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

/// Answers every request of a test `URLSession` from a handler. Nothing
/// reaches the network. A handler that throws a `URLError` simulates a
/// network loss.
final class MockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest, Data?) throws -> (Int, [String: String], Data)

    struct Logged: Sendable {
        var request: URLRequest
        var body: Data?
    }

    final class State: @unchecked Sendable {
        let lock = NSLock()
        var handler: Handler?
        var log: [Logged] = []
    }

    private static let state = State()

    /// Sets the handler and clears the log. Call it in `setUp`.
    static func reset(_ handler: Handler? = nil) {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.handler = handler
        state.log = []
    }

    static var requests: [Logged] {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.log
    }

    /// A session whose requests all go to this protocol.
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }

    static func readStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.readStream(request.httpBodyStream)
        Self.state.lock.lock()
        Self.state.log.append(Logged(request: request, body: body))
        let handler = Self.state.handler
        Self.state.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let (status, headers, data) = try handler(request, body)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

enum Fixture {
    static let t0 = UTCStamp("2026-12-17T05:00:00.000Z")!

    static func json(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// Decodes `a=1&b=2` form bodies.
    static func form(_ body: Data?) -> [String: String] {
        guard let body else { return [:] }
        var out: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            out[kv[0]] = kv[1].removingPercentEncoding ?? kv[1]
        }
        return out
    }

    static func tempDir(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)",
                                                                                 isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func query(_ request: URLRequest) -> [String: String] {
        var out: [String: String] = [:]
        for item in URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            out[item.name] = item.value ?? ""
        }
        return out
    }
}
