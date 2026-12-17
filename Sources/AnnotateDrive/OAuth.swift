import AnnotateCore
import CryptoKit
import Foundation

/// A Google OAuth client of type "Desktop app".
public struct OAuthClient: Equatable, Sendable {
    public var id: String
    public var secret: String?

    public init(id: String, secret: String? = nil) {
        self.id = id
        self.secret = secret
    }
}

/// Tokens of one Google account. Saved in the Keychain.
public struct OAuthTokens: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: UTCStamp
    public var scope: String?
    /// The account, from Drive `about`. Shown in `annotate sync status`.
    public var email: String?

    public init(accessToken: String, refreshToken: String?, expiresAt: UTCStamp, scope: String? = nil,
                email: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
        self.email = email
    }

    /// True when the person allowed Annotate to read shared sessions.
    public var canReadShared: Bool { grants(GoogleOAuth.readScope) }

    /// True when the person allowed Annotate to read calendar events (Meet participant names).
    public var canReadCalendar: Bool { canWriteCalendar || grants(GoogleOAuth.calendarReadScope) }

    /// True when the person allowed Annotate to edit calendar events (the recording link in the invite).
    public var canWriteCalendar: Bool { grants(GoogleOAuth.calendarScope) }

    /// True when the granted scopes include `scope`.
    public func grants(_ scope: String) -> Bool {
        (self.scope ?? "").split(separator: " ").contains { $0 == scope }
    }

    /// True when the token expires within `marginMs`.
    public func isExpired(now: UTCStamp, marginMs: Int64 = 60_000) -> Bool {
        expiresAt.milliseconds(since: now) <= marginMs
    }
}

/// PKCE (RFC 7636) with the S256 method.
public struct PKCE: Equatable, Sendable {
    public var verifier: String
    public var challenge: String

    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// A new random verifier of 64 characters.
    public static func random() -> PKCE {
        var generator = SystemRandomNumberGenerator()
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let verifier = String((0..<64).map { _ in alphabet[Int(generator.next(upperBound: UInt64(alphabet.count)))] })
        return PKCE(verifier: verifier)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The Google endpoints and the scopes that Annotate asks for.
public enum GoogleOAuth {
    /// Write access to the files that Annotate creates, and nothing else.
    public static let scope = "https://www.googleapis.com/auth/drive.file"
    /// Read access to Drive, so Annotate can pull sessions that a teammate shared.
    /// Google classes it as restricted: an unverified External client shows a
    /// warning once on the consent page. See docs/drive-sync.md.
    public static let readScope = "https://www.googleapis.com/auth/drive.readonly"
    /// The scopes of the teammate's pull sign-in, separated by a space.
    /// The person who records signs in with `scope` only (incremental
    /// authorization), so they never grant read access to their whole Drive.
    public static let requestedScopes = "\(scope) \(readScope)"
    /// Read and write access to calendar events: names Meet participants from the
    /// invite, and adds the recording link to the event. Google classes it as
    /// sensitive. Asked for only when a meeting calendar setting is on.
    public static let calendarScope = "https://www.googleapis.com/auth/calendar.events"
    /// Read-only calendar events. Annotate no longer asks for it; tokens that hold it can still read.
    public static let calendarReadScope = "https://www.googleapis.com/auth/calendar.events.readonly"
    public static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    public static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    public static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    public static func authorizationURL(client: OAuthClient, redirectURI: String, pkce: PKCE, state: String,
                                        scopes: String = scope, loginHint: String? = nil) -> URL {
        var c = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: client.id),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes),
            // Keep the scopes granted earlier when a later sign-in adds one.
            URLQueryItem(name: "include_granted_scopes", value: "true"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            // A refresh token, so that sync works for months without a new sign-in.
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ] + (loginHint.map { [URLQueryItem(name: "login_hint", value: $0)] } ?? [])
        return c.url!
    }

    struct TokenResponse: Decodable {
        var access_token: String
        var expires_in: Int64?
        var refresh_token: String?
        var scope: String?
    }

    static func tokens(from response: HTTPClient.Response, now: UTCStamp, keepRefreshToken: String? = nil) throws -> OAuthTokens {
        let t = try response.json(TokenResponse.self)
        return OAuthTokens(accessToken: t.access_token, refreshToken: t.refresh_token ?? keepRefreshToken,
                           expiresAt: now.advanced(byMilliseconds: (t.expires_in ?? 3600) * 1000), scope: t.scope)
    }

    static func tokenRequest(_ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = HTTPClient.form(fields)
        return request
    }

    /// Trades the authorization code for tokens.
    public static func exchange(code: String, client: OAuthClient, redirectURI: String, pkce: PKCE,
                                http: HTTPClient, now: UTCStamp = .now()) async throws -> OAuthTokens {
        var fields = [("code", code), ("client_id", client.id), ("redirect_uri", redirectURI),
                      ("grant_type", "authorization_code"), ("code_verifier", pkce.verifier)]
        if let secret = client.secret { fields.append(("client_secret", secret)) }
        let response = try http.check(try await http.send(tokenRequest(fields)))
        return try tokens(from: response, now: now)
    }

    /// Gets a new access token. `invalid_grant` means the sign-in ended: sign in again.
    public static func refresh(_ tokens: OAuthTokens, client: OAuthClient, http: HTTPClient,
                               now: UTCStamp = .now()) async throws -> OAuthTokens {
        guard let refreshToken = tokens.refreshToken else { throw DriveError.notSignedIn("No refresh token. Run: annotate sync login") }
        var fields = [("client_id", client.id), ("refresh_token", refreshToken), ("grant_type", "refresh_token")]
        if let secret = client.secret { fields.append(("client_secret", secret)) }
        let response = try await http.send(tokenRequest(fields))
        if response.status == 400 || response.status == 401 {
            var error = DriveError.from(status: response.status, body: response.body)
            error.kind = .auth
            throw error
        }
        var fresh = try self.tokens(from: try http.check(response), now: now, keepRefreshToken: refreshToken)
        fresh.email = tokens.email
        return fresh
    }

    /// Ends the grant at Google. Errors are ignored by `logout`: the local tokens go anyway.
    public static func revoke(_ tokens: OAuthTokens, http: HTTPClient) async throws {
        var request = URLRequest(url: revokeEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = HTTPClient.form([("token", tokens.refreshToken ?? tokens.accessToken)])
        try http.check(try await http.send(request))
    }
}

/// A one-shot HTTP server on 127.0.0.1 that receives the OAuth redirect.
///
/// Google allows any port on the loopback address for Desktop clients. The
/// server binds port 0, so the system picks a free one.
public final class LoopbackReceiver: @unchecked Sendable {
    public let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    public var redirectURI: String { "http://127.0.0.1:\(port)" }

    public init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw DriveError(message: "Cannot open a socket", kind: .permanent) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            close(fd)
            throw DriveError(message: "Cannot listen on 127.0.0.1", kind: .permanent)
        }
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        self.fd = fd
        self.port = UInt16(bigEndian: out.sin_port)
    }

    deinit { shutdown() }

    public func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        if !closed {
            closed = true
            close(fd)
        }
    }

    /// Waits for the browser to reach the redirect URI. Returns its query items.
    /// Requests with no `code` and no `error` (a favicon) get a 404 and the wait goes on.
    public func waitForRedirect(timeoutSeconds: Double = 300) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try self.acceptLoop(timeoutSeconds: timeoutSeconds) })
            }
        }
    }

    private func acceptLoop(timeoutSeconds: Double) throws -> [String: String] {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw DriveError(message: "The sign-in timed out. Run: annotate sync login", kind: .auth)
            }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, Int32(min(remaining, 1) * 1000))
            if ready <= 0 { continue }
            let client = accept(fd, nil, nil)
            if client < 0 { throw DriveError(message: "The sign-in listener closed", kind: .auth) }
            defer { close(client) }
            var buffer = [UInt8](repeating: 0, count: 8192)
            let n = read(client, &buffer, buffer.count)
            guard n > 0 else { continue }
            let request = String(decoding: buffer[0..<n], as: UTF8.self)
            let query = Self.query(ofRequest: request)
            if query["code"] != nil || query["error"] != nil {
                let ok = query["code"] != nil
                Self.respond(client, status: "200 OK", body: Self.page(ok: ok))
                return query
            }
            Self.respond(client, status: "404 Not Found", body: "")
        }
    }

    /// Parses `GET /?code=...&state=... HTTP/1.1`.
    static func query(ofRequest request: String) -> [String: String] {
        guard let line = request.split(separator: "\r\n").first ?? request.split(separator: "\n").first else { return [:] }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, let c = URLComponents(string: "http://127.0.0.1" + parts[1]) else { return [:] }
        var out: [String: String] = [:]
        for item in c.queryItems ?? [] { out[item.name] = item.value ?? "" }
        return out
    }

    static func respond(_ client: Int32, status: String, body: String) {
        let bytes = Array(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        let all = Array(head.utf8) + bytes
        _ = all.withUnsafeBytes { write(client, $0.baseAddress, all.count) }
    }

    static func page(ok: Bool) -> String {
        let title = ok ? "Annotate is connected to Google Drive" : "Annotate did not connect"
        let text = ok ? "You can close this tab. Sessions sync to the Annotate folder in your Drive."
                      : "Google did not grant access. Close this tab and try again from Annotate."
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
        <style>body{font:16px -apple-system,system-ui,sans-serif;background:#0d0d10;color:#f4f4f6;display:grid;place-items:center;height:100vh;margin:0}
        main{text-align:center;max-width:28rem}h1{font-size:22px;font-weight:600;margin:0 0 8px}p{color:#a0a0ab;margin:0}
        .dot{width:14px;height:14px;border-radius:50%;background:\(ok ? "#ff5a36" : "#77777f");margin:0 auto 20px}</style></head>
        <body><main><div class="dot"></div><h1>\(title)</h1><p>\(text)</p></main></body></html>
        """
    }
}
