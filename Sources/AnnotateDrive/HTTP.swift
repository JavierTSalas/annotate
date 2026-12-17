import AnnotateCore
import Foundation

/// An error from Google or from the network, classified for the sync queue.
public struct DriveError: Error, Equatable, Sendable, CustomStringConvertible {
    public var status: Int?
    /// Google's reason, for example `rateLimitExceeded` or `invalid_grant`.
    public var reason: String?
    public var message: String
    public var kind: SyncFailure.Kind

    public init(status: Int? = nil, reason: String? = nil, message: String, kind: SyncFailure.Kind) {
        self.status = status
        self.reason = reason
        self.message = message
        self.kind = kind
    }

    public var description: String {
        var parts: [String] = []
        if let status { parts.append("HTTP \(status)") }
        if let reason { parts.append(reason) }
        parts.append(message)
        return parts.joined(separator: ": ")
    }

    public var failure: SyncFailure { SyncFailure(kind, description) }

    public static func notSignedIn(_ why: String = "Not signed in. Run: annotate sync login") -> DriveError {
        DriveError(message: why, kind: .auth)
    }

    /// Maps a network error.
    public static func from(_ error: Error) -> DriveError {
        if let e = error as? DriveError { return e }
        if let failure = error as? SyncFailure { return DriveError(message: failure.message, kind: failure.kind) }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                return DriveError(message: url.localizedDescription, kind: .offline)
            default:
                return DriveError(message: url.localizedDescription, kind: .transient)
            }
        }
        if error is CancellationError { return DriveError(message: "Cancelled", kind: .transient) }
        return DriveError(message: String(describing: error), kind: .permanent)
    }

    /// Maps an HTTP error response from Google.
    public static func from(status: Int, body: Data) -> DriveError {
        let (reason, message) = parseGoogleError(body)
        let kind: SyncFailure.Kind
        switch status {
        case 401:
            kind = .auth
        case 403:
            switch reason {
            case "rateLimitExceeded", "userRateLimitExceeded", "backendError", "sharingRateLimitExceeded":
                kind = .transient
            case "insufficientPermissions", "insufficientFilePermissions", "authError":
                kind = .auth
            default:
                kind = .permanent
            }
        case 408, 429, 500...599:
            kind = .transient
        case 400 where reason == "invalid_grant":
            kind = .auth
        default:
            kind = .permanent
        }
        return DriveError(status: status, reason: reason, message: message ?? HTTPURLResponse.localizedString(forStatusCode: status), kind: kind)
    }

    /// Reads `{"error": {"errors": [{"reason": ...}], "message": ...}}` and
    /// the OAuth form `{"error": "invalid_grant", "error_description": ...}`.
    static func parseGoogleError(_ body: Data) -> (reason: String?, message: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            let text = String(decoding: body.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return (nil, text.isEmpty ? nil : text)
        }
        if let code = object["error"] as? String {
            return (code, object["error_description"] as? String)
        }
        if let error = object["error"] as? [String: Any] {
            let reason = (error["errors"] as? [[String: Any]])?.first?["reason"] as? String
                ?? error["status"] as? String
            return (reason, error["message"] as? String)
        }
        return (nil, nil)
    }
}

/// A thin layer on `URLSession`. Tests pass a session with a mock `URLProtocol`.
public struct HTTPClient: Sendable {
    public var session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public struct Response: Sendable {
        public var status: Int
        public var headers: [String: String]
        public var body: Data

        public func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        public func json<T: Decodable>(_ type: T.Type) throws -> T {
            do {
                return try JSONDecoder().decode(type, from: body)
            } catch {
                throw DriveError(status: status, message: "Unexpected response: \(error)", kind: .transient)
            }
        }
    }

    /// Sends a request. Network failures throw a classified `DriveError`.
    /// HTTP errors return a response; call `check` to turn them into errors.
    public func send(_ request: URLRequest) async throws -> Response {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DriveError.from(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw DriveError(message: "Not an HTTP response", kind: .transient)
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let k = k as? String, let v = v as? String { headers[k] = v }
        }
        return Response(status: http.statusCode, headers: headers, body: data)
    }

    /// Throws for any status outside 200...299.
    @discardableResult
    public func check(_ response: Response) throws -> Response {
        guard (200...299).contains(response.status) else {
            throw DriveError.from(status: response.status, body: response.body)
        }
        return response
    }

    public static func form(_ fields: [(String, String)]) -> Data {
        // RFC 3986 unreserved characters, ASCII only.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(fields.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
        }.joined(separator: "&").utf8)
    }
}
