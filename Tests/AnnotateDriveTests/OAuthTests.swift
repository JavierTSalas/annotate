import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

final class OAuthTests: XCTestCase {
    override func setUp() {
        MockURLProtocol.reset()
    }

    func testPKCEMatchesRFC7636AppendixB() {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(pkce.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testRandomPKCE() {
        let a = PKCE.random(), b = PKCE.random()
        XCTAssertEqual(a.verifier.count, 64)
        XCTAssertEqual(a.challenge.count, 43)
        XCTAssertNotEqual(a.verifier, b.verifier)
        XCTAssertFalse(a.challenge.contains("="))
    }

    func testAuthorizationURL() throws {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let url = GoogleOAuth.authorizationURL(client: OAuthClient(id: "cid.apps.googleusercontent.com"),
                                               redirectURI: "http://127.0.0.1:53111", pkce: pkce, state: "st")
        XCTAssertEqual(url.host, "accounts.google.com")
        let q = Fixture.query(URLRequest(url: url))
        XCTAssertEqual(q["client_id"], "cid.apps.googleusercontent.com")
        XCTAssertEqual(q["scope"], "https://www.googleapis.com/auth/drive.file", "The recorder grants drive.file only")
        XCTAssertEqual(q["include_granted_scopes"], "true")
        let pull = GoogleOAuth.authorizationURL(client: OAuthClient(id: "cid"), redirectURI: "http://127.0.0.1:1",
                                                pkce: pkce, state: "st", scopes: GoogleOAuth.requestedScopes)
        XCTAssertEqual(Fixture.query(URLRequest(url: pull))["scope"],
                       "https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/drive.readonly")
        XCTAssertEqual(q["code_challenge"], pkce.challenge)
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["access_type"], "offline")
        XCTAssertEqual(q["response_type"], "code")
        XCTAssertEqual(q["redirect_uri"], "http://127.0.0.1:53111")
        XCTAssertEqual(q["state"], "st")
    }

    func testExchangePostsTheFormAndParsesTokens() async throws {
        MockURLProtocol.reset { request, _ in
            XCTAssertEqual(request.url?.absoluteString, "https://oauth2.googleapis.com/token")
            return (200, ["Content-Type": "application/json"],
                    Fixture.json(["access_token": "at", "expires_in": 3599, "refresh_token": "rt",
                                  "scope": "https://www.googleapis.com/auth/drive.file", "token_type": "Bearer"]))
        }
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let tokens = try await GoogleOAuth.exchange(code: "4/abc", client: OAuthClient(id: "cid", secret: "sec"),
                                                    redirectURI: "http://127.0.0.1:5000", pkce: pkce,
                                                    http: HTTPClient(session: MockURLProtocol.session()),
                                                    now: Fixture.t0)
        XCTAssertEqual(tokens.accessToken, "at")
        XCTAssertEqual(tokens.refreshToken, "rt")
        XCTAssertEqual(tokens.expiresAt, Fixture.t0.advanced(byMilliseconds: 3_599_000))

        let logged = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(logged.request.httpMethod, "POST")
        XCTAssertEqual(logged.request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        let form = Fixture.form(logged.body)
        XCTAssertEqual(form["code"], "4/abc")
        XCTAssertEqual(form["client_id"], "cid")
        XCTAssertEqual(form["client_secret"], "sec")
        XCTAssertEqual(form["grant_type"], "authorization_code")
        XCTAssertEqual(form["code_verifier"], pkce.verifier)
        XCTAssertEqual(form["redirect_uri"], "http://127.0.0.1:5000")
    }

    func testExchangeWithoutSecretSendsNone() async throws {
        MockURLProtocol.reset { _, _ in (200, [:], Fixture.json(["access_token": "at", "expires_in": 60])) }
        _ = try await GoogleOAuth.exchange(code: "c", client: OAuthClient(id: "cid"), redirectURI: "http://127.0.0.1:1",
                                           pkce: .random(), http: HTTPClient(session: MockURLProtocol.session()))
        XCTAssertNil(Fixture.form(MockURLProtocol.requests.first?.body)["client_secret"])
    }

    func testRefreshKeepsTheRefreshTokenAndEmail() async throws {
        MockURLProtocol.reset { _, _ in (200, [:], Fixture.json(["access_token": "new", "expires_in": 3600])) }
        let old = OAuthTokens(accessToken: "old", refreshToken: "rt", expiresAt: Fixture.t0, email: "me@example.com")
        let fresh = try await GoogleOAuth.refresh(old, client: OAuthClient(id: "cid", secret: "s"),
                                                  http: HTTPClient(session: MockURLProtocol.session()), now: Fixture.t0)
        XCTAssertEqual(fresh.accessToken, "new")
        XCTAssertEqual(fresh.refreshToken, "rt")
        XCTAssertEqual(fresh.email, "me@example.com")
        let form = Fixture.form(MockURLProtocol.requests.first?.body)
        XCTAssertEqual(form["grant_type"], "refresh_token")
        XCTAssertEqual(form["refresh_token"], "rt")
    }

    func testRefreshInvalidGrantIsAnAuthError() async throws {
        MockURLProtocol.reset { _, _ in
            (400, [:], Fixture.json(["error": "invalid_grant", "error_description": "Token has been expired or revoked."]))
        }
        let old = OAuthTokens(accessToken: "old", refreshToken: "rt", expiresAt: Fixture.t0)
        do {
            _ = try await GoogleOAuth.refresh(old, client: OAuthClient(id: "cid"),
                                              http: HTTPClient(session: MockURLProtocol.session()))
            XCTFail("expected an error")
        } catch let error as DriveError {
            XCTAssertEqual(error.kind, .auth)
            XCTAssertEqual(error.reason, "invalid_grant")
        }
    }

    func testQueryOfRequestLine() {
        let q = LoopbackReceiver.query(ofRequest: "GET /?state=xyz&code=4%2Fabc&scope=a%20b HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        XCTAssertEqual(q["code"], "4/abc")
        XCTAssertEqual(q["state"], "xyz")
        XCTAssertEqual(q["scope"], "a b")
        XCTAssertEqual(LoopbackReceiver.query(ofRequest: "GET /favicon.ico HTTP/1.1\r\n\r\n"), [:])
        XCTAssertEqual(LoopbackReceiver.query(ofRequest: ""), [:])
    }

    func testLoopbackReceiverGetsTheRedirect() async throws {
        let receiver = try LoopbackReceiver()
        XCTAssertGreaterThan(receiver.port, 0)
        XCTAssertEqual(receiver.redirectURI, "http://127.0.0.1:\(receiver.port)")
        let wait = Task { try await receiver.waitForRedirect(timeoutSeconds: 10) }

        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let browser = URLSession(configuration: config)
        let (_, favicon) = try await browser.data(from: URL(string: receiver.redirectURI + "/favicon.ico")!)
        XCTAssertEqual((favicon as? HTTPURLResponse)?.statusCode, 404)

        let (page, response) = try await browser.data(from: URL(string: receiver.redirectURI + "/?code=abc&state=xyz")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: page, as: UTF8.self).contains("connected"))

        let query = try await wait.value
        XCTAssertEqual(query["code"], "abc")
        XCTAssertEqual(query["state"], "xyz")
        receiver.shutdown()
    }

    func testLoopbackReceiverTimesOut() async throws {
        let receiver = try LoopbackReceiver()
        do {
            _ = try await receiver.waitForRedirect(timeoutSeconds: 0.2)
            XCTFail("expected a timeout")
        } catch let error as DriveError {
            XCTAssertEqual(error.kind, .auth)
        }
    }
}

final class HTTPErrorTests: XCTestCase {
    private func google(_ reason: String) -> Data {
        Fixture.json(["error": ["code": 403, "message": "m", "errors": [["reason": reason, "domain": "usageLimits"]]]])
    }

    func testStatusClassification() {
        XCTAssertEqual(DriveError.from(status: 401, body: Data()).kind, .auth)
        XCTAssertEqual(DriveError.from(status: 403, body: google("rateLimitExceeded")).kind, .transient)
        XCTAssertEqual(DriveError.from(status: 403, body: google("userRateLimitExceeded")).kind, .transient)
        let full = DriveError.from(status: 403, body: google("storageQuotaExceeded"))
        XCTAssertEqual(full.kind, .permanent)
        XCTAssertEqual(full.reason, "storageQuotaExceeded")
        XCTAssertEqual(full.message, "m")
        XCTAssertEqual(DriveError.from(status: 429, body: Data()).kind, .transient)
        XCTAssertEqual(DriveError.from(status: 503, body: Data("Service Unavailable".utf8)).kind, .transient)
        XCTAssertEqual(DriveError.from(status: 400, body: Fixture.json(["error": "invalid_grant"])).kind, .auth)
        XCTAssertEqual(DriveError.from(status: 400, body: Data()).kind, .permanent)
    }

    func testNetworkClassification() {
        XCTAssertEqual(DriveError.from(URLError(.notConnectedToInternet)).kind, .offline)
        XCTAssertEqual(DriveError.from(URLError(.networkConnectionLost)).kind, .offline)
        XCTAssertEqual(DriveError.from(URLError(.timedOut)).kind, .transient)
        XCTAssertEqual(DriveError.from(SyncFailure(.permanent, "x")).kind, .permanent)
        XCTAssertEqual(DriveError.from(CancellationError()).kind, .transient)
    }

    func testFailureText() {
        let e = DriveError(status: 503, reason: "backendError", message: "Try later", kind: .transient)
        XCTAssertEqual(e.description, "HTTP 503: backendError: Try later")
        XCTAssertEqual(e.failure, SyncFailure(.transient, "HTTP 503: backendError: Try later"))
    }

    func testFormEncoding() {
        let body = String(decoding: HTTPClient.form([("a", "x y/z+"), ("b", "1")]), as: UTF8.self)
        XCTAssertEqual(body, "a=x%20y%2Fz%2B&b=1")
    }
}

final class GoogleAuthTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        MockURLProtocol.reset()
        dir = try Fixture.tempDir("auth")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeAuth(_ tokens: OAuthTokens?) throws -> (GoogleAuth, FileTokenStore) {
        let store = FileTokenStore(url: dir.appendingPathComponent("tokens.json"))
        if let tokens { try store.save(tokens) }
        let auth = GoogleAuth(client: OAuthClient(id: "cid", secret: "s"), store: store,
                              http: HTTPClient(session: MockURLProtocol.session()), clock: { Fixture.t0 })
        return (auth, store)
    }

    func testValidTokenNeedsNoRequest() async throws {
        let (auth, _) = try makeAuth(OAuthTokens(accessToken: "a1", refreshToken: "r",
                                             expiresAt: Fixture.t0.advanced(byMilliseconds: 3_600_000)))
        let token = try await auth.accessToken()
        XCTAssertEqual(token, "a1")
        XCTAssertTrue(MockURLProtocol.requests.isEmpty)
    }

    func testExpiredTokenRefreshesAndIsSaved() async throws {
        MockURLProtocol.reset { _, _ in (200, [:], Fixture.json(["access_token": "a2", "expires_in": 3600])) }
        let (auth, store) = try makeAuth(OAuthTokens(accessToken: "a1", refreshToken: "r",
                                                 expiresAt: Fixture.t0.advanced(byMilliseconds: 30_000)))
        let token = try await auth.accessToken()
        XCTAssertEqual(token, "a2")
        let saved = try XCTUnwrap(try store.load())
        XCTAssertEqual(saved.accessToken, "a2")
        XCTAssertEqual(saved.refreshToken, "r")
        XCTAssertEqual(saved.expiresAt, Fixture.t0.advanced(byMilliseconds: 3_600_000))
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func test401RefreshesOnceAndRetries() async throws {
        MockURLProtocol.reset { request, _ in
            if request.url?.host == "oauth2.googleapis.com" {
                return (200, [:], Fixture.json(["access_token": "fresh", "expires_in": 3600]))
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh" {
                return (200, [:], Fixture.json(["user": ["emailAddress": "me@example.com", "displayName": "Me"]]))
            }
            return (401, [:], Fixture.json(["error": ["code": 401, "message": "Invalid Credentials"]]))
        }
        let (auth, _) = try makeAuth(OAuthTokens(accessToken: "stale", refreshToken: "r",
                                             expiresAt: Fixture.t0.advanced(byMilliseconds: 3_600_000)))
        let about = try await DriveClient(auth: auth).about()
        XCTAssertEqual(about.emailAddress, "me@example.com")
        let hosts = MockURLProtocol.requests.compactMap { $0.request.url?.host }
        XCTAssertEqual(hosts, ["www.googleapis.com", "oauth2.googleapis.com", "www.googleapis.com"])
    }

    func testValidAccessTokenRequiresTheScope() async throws {
        let later = Fixture.t0.advanced(byMilliseconds: 3_600_000)
        let (auth, _) = try makeAuth(OAuthTokens(accessToken: "a1", refreshToken: "r", expiresAt: later,
                                             scope: GoogleOAuth.scope))
        do {
            _ = try await auth.validAccessToken(requiring: GoogleOAuth.calendarScope)
            XCTFail("expected an error")
        } catch let error as DriveError {
            XCTAssertEqual(error.kind, .auth)
            XCTAssertEqual(error.reason, "missing_scope")
        }
        try await auth.save(OAuthTokens(accessToken: "a2", refreshToken: "r", expiresAt: later,
                                        scope: "\(GoogleOAuth.scope) \(GoogleOAuth.calendarScope)"))
        let token = try await auth.validAccessToken(requiring: GoogleOAuth.calendarScope)
        XCTAssertEqual(token, "a2")
    }

    func testScopeFlags() {
        let t = OAuthTokens(accessToken: "a", refreshToken: nil, expiresAt: Fixture.t0,
                            scope: "\(GoogleOAuth.scope) \(GoogleOAuth.calendarScope)")
        XCTAssertTrue(t.canReadCalendar)
        XCTAssertTrue(t.canWriteCalendar)
        let readOnly = OAuthTokens(accessToken: "a", refreshToken: nil, expiresAt: Fixture.t0,
                                   scope: GoogleOAuth.calendarReadScope)
        XCTAssertTrue(readOnly.canReadCalendar)
        XCTAssertFalse(readOnly.canWriteCalendar)
        XCTAssertFalse(t.canReadShared)
        XCTAssertTrue(t.grants(GoogleOAuth.scope))
        XCTAssertFalse(OAuthTokens(accessToken: "a", refreshToken: nil, expiresAt: Fixture.t0).canReadCalendar)
    }

    func testNotSignedInIsAnAuthError() async throws {
        let (auth, _) = try makeAuth(nil)
        let signedIn = await auth.isSignedIn
        XCTAssertFalse(signedIn)
        do {
            _ = try await auth.accessToken()
            XCTFail("expected an error")
        } catch let error as DriveError {
            XCTAssertEqual(error.kind, .auth)
        }
    }

    func testSignOutDeletesTokens() async throws {
        MockURLProtocol.reset { _, _ in (200, [:], Data()) }
        let (auth, store) = try makeAuth(OAuthTokens(accessToken: "a", refreshToken: "r", expiresAt: Fixture.t0))
        try await auth.signOut()
        XCTAssertNil(try store.load())
        XCTAssertEqual(MockURLProtocol.requests.first?.request.url?.host, "oauth2.googleapis.com")
        XCTAssertEqual(Fixture.form(MockURLProtocol.requests.first?.body)["token"], "r")
    }
}

final class DriveSettingsTests: XCTestCase {
    func testLoadSaveAndEnvironment() throws {
        let dir = try Fixture.tempDir("settings")
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = ["ANNOTATE_SUPPORT_DIR": dir.path]
        XCTAssertEqual(DriveSettings.load(environment: env), DriveSettings())
        XCTAssertNil(DriveSettings.load(environment: env).oauthClient)

        let saved = DriveSettings(clientId: "file-id", clientSecret: "file-secret")
        try saved.save(environment: env)
        XCTAssertEqual(DriveSettings.url(environment: env).path, dir.appendingPathComponent("drive.json").path)
        let mode = try FileManager.default.attributesOfItem(atPath: DriveSettings.url(environment: env).path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o644],
                                              ofItemAtPath: DriveSettings.url(environment: env).path)
        _ = DriveSettings.load(environment: env)
        let fixed = try FileManager.default.attributesOfItem(atPath: DriveSettings.url(environment: env).path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(fixed?.intValue, 0o600)
        XCTAssertEqual(DriveSettings.load(environment: env), saved)
        XCTAssertEqual(DriveSettings.load(environment: env).oauthClient, OAuthClient(id: "file-id", secret: "file-secret"))

        var withEnv = env
        withEnv["ANNOTATE_GOOGLE_CLIENT_ID"] = "env-id"
        let loaded = DriveSettings.load(environment: withEnv)
        XCTAssertEqual(loaded.clientId, "env-id")
        XCTAssertEqual(loaded.clientSecret, "file-secret")

        XCTAssertEqual(AnnotateDrive.queueStore(environment: env).url.path,
                       dir.appendingPathComponent("sync-queue.json").path)
    }

    /// A test run must never read or change the real sign-in, or make macOS ask for it.
    func testTestsNeverReachTheKeychain() throws {
        let store = KeychainTokenStore(service: "app.annotate.test-\(UUID().uuidString)")
        XCTAssertTrue(KeychainTokenStore.isTesting)
        XCTAssertNil(try store.load())
        XCTAssertThrowsError(try store.delete())
        XCTAssertThrowsError(try store.save(OAuthTokens(accessToken: "a", refreshToken: "r", expiresAt: .now(), scope: "s", email: nil)))
        XCTAssertNil(try KeychainTokenStore().load())
    }

    func testTokenStoreChoice() {
        XCTAssertTrue(TokenStores.standard(environment: ["ANNOTATE_TOKEN_FILE": "/tmp/t.json"]) is FileTokenStore)
        XCTAssertTrue(TokenStores.standard(environment: [:]) is KeychainTokenStore)
    }
}
