import AnnotateCore
import Foundation
import Security

/// Where the Google tokens live.
public protocol TokenStoring: Sendable {
    /// Reads without any system dialog. Throws a `.keychain` error when the
    /// read needs the person's OK.
    func load() throws -> OAuthTokens?
    /// `allowUI` lets the system show its Keychain dialog. Only call it with
    /// `true` on a path where the person expects it, after Annotate explains why.
    func load(allowUI: Bool) throws -> OAuthTokens?
    func save(_ tokens: OAuthTokens) throws
    func delete() throws
    /// True when a sign-in is stored. Reads no secret, so it never shows a dialog.
    func hasTokens() -> Bool
    /// Makes the caller the owner of the stored item, so it reads it later without a dialog.
    func takeOwnership(_ tokens: OAuthTokens) throws
}

extension TokenStoring {
    public func load(allowUI: Bool) throws -> OAuthTokens? { try load() }
    public func hasTokens() -> Bool { ((try? load()) ?? nil) != nil }
    /// Makes the caller the owner of the stored item, so it reads it later
    /// without a dialog. Most stores just save.
    public func takeOwnership(_ tokens: OAuthTokens) throws { try save(tokens) }
}

/// The login Keychain. One generic password item holds the tokens as JSON.
///
/// The item lives in the file-based login keychain. Its access list names
/// the program that created it; any other program that reads the secret
/// gets a macOS dialog, and no query flag stops that dialog (the old
/// no-UI switch covers only the unlock dialog). Reading attributes needs no
/// OK. So the item carries its writer's tag in `kSecAttrGeneric`, and
/// `load()` reads the secret only when that tag is this program's own
/// signature: the same team and the same signing identifier. Otherwise it throws a `.keychain` error and reads nothing.
/// Only `load(allowUI: true)`, on a path the person chose, reads anyway.
///
/// A test process never gets near it: there is no sign-in to read, and a write fails. A test
/// that draws a settings page would otherwise read the real sign-in of the person, and macOS
/// would ask them for it.
public struct KeychainTokenStore: TokenStoring {
    public var service: String
    public var account: String
    /// This program's tag, from `KeychainTokenStore.signingTag()`. Nil for an
    /// ad hoc build: such a program never reads the secret by itself.
    public var writer: String?
    /// Longest wait for one query. A query that still blocks counts as
    /// "needs Keychain access"; the whole `load()` stays under 3 s.
    public var timeoutSeconds: Double

    public init(service: String = "app.annotate.google-drive", account: String = "default",
                writer: String? = KeychainTokenStore.signingTag(), timeoutSeconds: Double = 1.2) {
        self.service = service
        self.account = account
        self.writer = writer
        self.timeoutSeconds = timeoutSeconds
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

    /// `kSecUseAuthenticationUI` = `kSecUseAuthenticationUIFail`, spelled out
    /// because the constants are deprecated. Kept as a second guard only.
    static let authUIKey = "u_AuthUI"
    static let authUIFail = "u_AuthUIF"

    /// "teamid:XXXXXXXXXX;id:app.annotate.Annotate" when this program has a
    /// team signature. The access list of the item names the program that
    /// made it, so the tag names that program, not only its team. A rebuild
    /// with the same team and identifier keeps its designated requirement and
    /// reads the item without a dialog. Another program of the team, such as
    /// the CLI in the bundle, does not match and asks the app instead.
    public static func signingTag() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &info)
                == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let identifier = dict[kSecCodeInfoIdentifier as String] as? String, !identifier.isEmpty
        else { return nil }
        return "teamid:\(team);id:\(identifier)"
    }

    /// True when a program with tag `writer` may read an item tagged `owner`
    /// without a dialog.
    static func trusts(owner: String?, writer: String?) -> Bool {
        guard let writer, let owner else { return false }
        return owner == writer
    }

    public func load() throws -> OAuthTokens? { try load(allowUI: false) }

    public func load(allowUI: Bool) throws -> OAuthTokens? {
        if Self.isTesting { return nil }
        if !allowUI {
            guard let owner = try ownerTag() else { return nil }
            guard Self.trusts(owner: owner.tag, writer: writer) else { throw Self.keychainAccessError() }
        }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowUI { q[Self.authUIKey] = Self.authUIFail }
        let (status, item) = allowUI ? Self.copy(q) : try Self.copy(q, timeoutSeconds: timeoutSeconds)
        if status == errSecItemNotFound { return nil }
        if Self.needsUI(status) { throw Self.keychainAccessError() }
        guard status == errSecSuccess, let data = item as? Data else { throw Self.error(status, "read") }
        return try AnnotateJSON.decoder().decode(OAuthTokens.self, from: data)
    }

    struct Owner { var tag: String? }

    /// The item's writer tag. Reads attributes only, never the secret.
    /// Nil when there is no item.
    func ownerTag() throws -> Owner? {
        if Self.isTesting { return nil }
        var q = query
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[Self.authUIKey] = Self.authUIFail
        let (status, item) = try Self.copy(q, timeoutSeconds: timeoutSeconds)
        if status == errSecItemNotFound { return nil }
        if Self.needsUI(status) { throw Self.keychainAccessError() }
        guard status == errSecSuccess, let attributes = item as? [String: Any] else { throw Self.error(status, "read") }
        let tag = (attributes[kSecAttrGeneric as String] as? Data).map { String(decoding: $0, as: UTF8.self) }
        return Owner(tag: tag)
    }

    public func hasTokens() -> Bool { ((try? ownerTag()) ?? nil) != nil }

    /// Updates the item only when this program owns it, so a refresh never
    /// shows a dialog. Throws a `.keychain` error otherwise.
    public func save(_ tokens: OAuthTokens) throws {
        try refuseInTests()
        guard let owner = try ownerTag() else { return try add(Self.encode(tokens)) }
        guard Self.trusts(owner: owner.tag, writer: writer) else { throw Self.keychainAccessError() }
        var match = query
        match[Self.authUIKey] = Self.authUIFail
        let update = SecItemUpdate(match as CFDictionary, [kSecValueData as String: try Self.encode(tokens)] as CFDictionary)
        if update == errSecSuccess { return }
        if Self.needsUI(update) { throw Self.keychainAccessError() }
        guard update == errSecItemNotFound else { throw Self.error(update, "update") }
        try add(Self.encode(tokens))
    }

    /// Deletes the item and adds it again with this program's tag, so this
    /// program reads it later without a dialog. For a sign-in, or after
    /// `load(allowUI: true)`, on a path the person chose.
    public func takeOwnership(_ tokens: OAuthTokens) throws {
        try refuseInTests()
        let data = try Self.encode(tokens)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status, "replace") }
        try add(data)
    }

    private static func encode(_ tokens: OAuthTokens) throws -> Data {
        try AnnotateJSON.encoder(pretty: false).encode(tokens)
    }

    private func add(_ data: Data) throws {
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecAttrLabel as String] = "Annotate Google Drive sign-in"
        if let writer { add[kSecAttrGeneric as String] = Data(writer.utf8) }
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status, "save") }
    }

    public func delete() throws {
        try refuseInTests()
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status, "delete") }
    }

    static func needsUI(_ status: OSStatus) -> Bool {
        status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecUserCanceled
            || status == errSecInteractionRequired
    }

    static func keychainAccessError() -> DriveError {
        DriveError(reason: "keychain_access",
                   message: "Annotate needs your OK to read its Google sign-in in the Keychain. Open Annotate, or run: annotate sync unlock",
                   kind: .keychain)
    }

    final class Box: @unchecked Sendable {
        var result: (OSStatus, CFTypeRef?)?
    }

    static func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item)
    }

    /// The query on its own thread, with a deadline, so a blocked query
    /// never holds the caller.
    static func copy(_ query: [String: Any], timeoutSeconds: Double) throws -> (OSStatus, CFTypeRef?) {
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let q = query
        Thread.detachNewThread {
            let result = copy(q)
            box.result = result
            done.signal()
        }
        guard done.wait(timeout: .now() + timeoutSeconds) == .success, let result = box.result else {
            throw keychainAccessError()
        }
        return result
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

    /// True when a sign-in is stored. Never shows a Keychain dialog.
    public var isSignedIn: Bool { cached != nil || store.hasTokens() }

    /// Reads the sign-in with the system's Keychain dialog allowed, then makes
    /// this program the owner of the item, so later reads need no dialog.
    /// Call it only on a path where the person expects the dialog.
    @discardableResult
    public func unlock() throws -> OAuthTokens? {
        guard let tokens = try store.load(allowUI: true) else { return nil }
        try? store.takeOwnership(tokens)
        cached = tokens
        return tokens
    }

    /// Reads the sign-in with the dialog allowed, and keeps it for this run only.
    /// For a program that must not take the item from the app, like an ad hoc CLI.
    @discardableResult
    public func unlockWithoutOwnership() throws -> OAuthTokens? {
        guard let tokens = try store.load(allowUI: true) else { return nil }
        cached = tokens
        return tokens
    }

    /// A token that is valid for at least one more minute.
    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let current = try tokens() else { throw DriveError.notSignedIn() }
        if !forceRefresh, !current.isExpired(now: clock()) { return current.accessToken }
        guard let client else {
            throw DriveError(message: "No Google client id. Run: annotate sync config --client-id ID --client-secret SECRET",
                             kind: .auth)
        }
        let fresh = try await GoogleOAuth.refresh(current, client: client, http: http, now: clock())
        do {
            try store.save(fresh)
        } catch let error as DriveError where error.kind == .keychain {
            // The fresh token still works for this run; the next unlock saves it.
        }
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

    /// Saves a new sign-in and makes this program the owner of the item.
    public func save(_ tokens: OAuthTokens) throws {
        try store.takeOwnership(tokens)
        cached = tokens
    }

    /// Revokes the grant at Google when possible, and deletes the local tokens.
    public func signOut() async throws {
        if let current = (try? tokens()) ?? nil { try? await GoogleOAuth.revoke(current, http: http) }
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
