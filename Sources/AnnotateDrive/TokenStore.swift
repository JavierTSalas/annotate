import AnnotateCore
import Foundation
import Security

/// Where the Google tokens live.
public protocol TokenStoring: Sendable {
    func load() throws -> OAuthTokens?
    func save(_ tokens: OAuthTokens) throws
    func delete() throws
}

/// The login Keychain. One generic password item holds the tokens as JSON.
///
/// A test process never gets near it: there is no sign-in to read, and a write fails. A test
/// that draws a settings page would otherwise read the real sign-in of the person, and macOS
/// would ask them for it.
public struct KeychainTokenStore: TokenStoring {
    public var service: String
    public var account: String

    public init(service: String = "app.annotate.google-drive", account: String = "default") {
        self.service = service
        self.account = account
    }

    static let isTesting = NSClassFromString("XCTestCase") != nil

    private func refuseInTests() throws {
        if Self.isTesting { throw DriveError(message: "A test must not change the Keychain.", kind: .auth) }
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func load() throws -> OAuthTokens? {
        if Self.isTesting { return nil }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Self.error(status, "read") }
        return try AnnotateJSON.decoder().decode(OAuthTokens.self, from: data)
    }

    public func save(_ tokens: OAuthTokens) throws {
        try refuseInTests()
        let data = try AnnotateJSON.encoder(pretty: false).encode(tokens)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw Self.error(update, "update") }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecAttrLabel as String] = "Annotate Google Drive sign-in"
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status, "save") }
    }

    public func delete() throws {
        try refuseInTests()
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status, "delete") }
    }

    static func error(_ status: OSStatus, _ verb: String) -> DriveError {
        let text = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
        return DriveError(message: "Cannot \(verb) the Google sign-in in the Keychain: \(text)", kind: .auth)
    }
}

/// A JSON file with mode 0600. For tests, and for CI with `ANNOTATE_TOKEN_FILE`.
public struct FileTokenStore: TokenStoring {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() throws -> OAuthTokens? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try AnnotateJSON.decoder().decode(OAuthTokens.self, from: Data(contentsOf: url))
    }

    public func save(_ tokens: OAuthTokens) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AnnotateJSON.encoder().encode(tokens).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func delete() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

public enum TokenStores {
    /// The Keychain, or the file in `ANNOTATE_TOKEN_FILE` when it is set.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> any TokenStoring {
        if let path = environment["ANNOTATE_TOKEN_FILE"], !path.isEmpty {
            return FileTokenStore(url: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        return KeychainTokenStore()
    }
}

/// Gives a valid access token. Refreshes it when it is about to expire.
public actor GoogleAuth {
    public let client: OAuthClient?
    public let store: any TokenStoring
    public let http: HTTPClient
    private let clock: @Sendable () -> UTCStamp
    private var cached: OAuthTokens?

    public init(client: OAuthClient?, store: any TokenStoring, http: HTTPClient = HTTPClient(),
                clock: @escaping @Sendable () -> UTCStamp = { .now() }) {
        self.client = client
        self.store = store
        self.http = http
        self.clock = clock
    }

    public func tokens() throws -> OAuthTokens? {
        if let cached { return cached }
        cached = try store.load()
        return cached
    }

    public var isSignedIn: Bool { ((try? tokens()) ?? nil) != nil }

    /// A token that is valid for at least one more minute.
    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let current = try tokens() else { throw DriveError.notSignedIn() }
        if !forceRefresh, !current.isExpired(now: clock()) { return current.accessToken }
        guard let client else {
            throw DriveError(message: "No Google client id. Run: annotate sync config --client-id ID --client-secret SECRET",
                             kind: .auth)
        }
        let fresh = try await GoogleOAuth.refresh(current, client: client, http: http, now: clock())
        try store.save(fresh)
        cached = fresh
        return fresh.accessToken
    }

    /// A valid token whose grant includes `scope`. Throws an `.auth` error when
    /// the person has not granted it yet: call `signIn(open:extraScopes:)` with it.
    public func validAccessToken(requiring scope: String) async throws -> String {
        guard let current = try tokens() else { throw DriveError.notSignedIn() }
        if current.scope != nil, !current.grants(scope) {
            throw DriveError(reason: "missing_scope", message: "Sign in again to allow \(scope)", kind: .auth)
        }
        return try await accessToken()
    }

    public func save(_ tokens: OAuthTokens) throws {
        try store.save(tokens)
        cached = tokens
    }

    /// Revokes the grant at Google when possible, and deletes the local tokens.
    public func signOut() async throws {
        if let current = try tokens() { try? await GoogleOAuth.revoke(current, http: http) }
        try store.delete()
        cached = nil
    }

    /// Browser sign-in: opens the consent page, waits for the loopback
    /// redirect, and saves the tokens.
    ///
    /// - Parameter open: opens the URL in the browser. The app and the CLI pass `NSWorkspace.open`.
    /// - Parameter includeRead: also ask for `drive.readonly`, to pull shared sessions.
    /// - Parameter extraScopes: more scopes to ask for, such as `GoogleOAuth.calendarScope`.
    ///   Earlier grants stay (include_granted_scopes).
    public func signIn(open: @Sendable (URL) -> Void, includeRead: Bool = false, extraScopes: [String] = [],
                       timeoutSeconds: Double = 300) async throws -> OAuthTokens {
        guard let client else {
            throw DriveError(message: "No Google client id. Run: annotate sync config --client-id ID --client-secret SECRET",
                             kind: .auth)
        }
        let receiver = try LoopbackReceiver()
        defer { receiver.shutdown() }
        let pkce = PKCE.random()
        let state = PKCE.random().verifier
        open(GoogleOAuth.authorizationURL(client: client, redirectURI: receiver.redirectURI, pkce: pkce, state: state,
                                          scopes: ([includeRead ? GoogleOAuth.requestedScopes : GoogleOAuth.scope]
                                                   + extraScopes).joined(separator: " ")))
        let query = try await receiver.waitForRedirect(timeoutSeconds: timeoutSeconds)
        if let error = query["error"] {
            throw DriveError(reason: error, message: "Google did not grant access", kind: .auth)
        }
        guard query["state"] == state else {
            throw DriveError(message: "The sign-in response does not match the request", kind: .auth)
        }
        guard let code = query["code"] else { throw DriveError(message: "No authorization code", kind: .auth) }
        var tokens = try await GoogleOAuth.exchange(code: code, client: client, redirectURI: receiver.redirectURI,
                                                    pkce: pkce, http: http, now: clock())
        guard (tokens.scope ?? GoogleOAuth.scope).contains(GoogleOAuth.scope) else {
            throw DriveError(message: "Google did not grant Drive access. Allow it on the consent page.", kind: .auth)
        }
        try save(tokens)
        if let about = try? await DriveClient(auth: self).about() {
            tokens.email = about.emailAddress
            try save(tokens)
        }
        return tokens
    }
}
