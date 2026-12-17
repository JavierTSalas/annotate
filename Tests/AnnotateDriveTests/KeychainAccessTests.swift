import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

/// A store whose item belongs to another program: reads without UI fail,
/// reads with UI succeed (the person chose Allow).
final class LockedTokenStore: TokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: OAuthTokens?
    private var owned = false
    private(set) var uiReads = 0
    private(set) var ownershipTaken = 0

    init(_ tokens: OAuthTokens?) { self.tokens = tokens }

    func load() throws -> OAuthTokens? {
        lock.lock(); defer { lock.unlock() }
        guard tokens != nil else { return nil }
        if !owned { throw KeychainTokenStore.keychainAccessError() }
        return tokens
    }

    func load(allowUI: Bool) throws -> OAuthTokens? {
        if !allowUI { return try load() }
        lock.lock(); defer { lock.unlock() }
        uiReads += 1
        return tokens
    }

    func save(_ tokens: OAuthTokens) throws {
        lock.lock(); defer { lock.unlock() }
        if !owned { throw KeychainTokenStore.keychainAccessError() }
        self.tokens = tokens
    }

    func delete() throws {
        lock.lock(); defer { lock.unlock() }
        tokens = nil
    }

    func hasTokens() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return tokens != nil
    }

    func takeOwnership(_ tokens: OAuthTokens) throws {
        lock.lock(); defer { lock.unlock() }
        ownershipTaken += 1
        owned = true
        self.tokens = tokens
    }
}

final class KeychainAccessTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try Fixture.tempDir("keychain")
        let fake = FakeDrive()
        fake.set { $0.recordingSize = 1_000 }
        MockURLProtocol.reset { request, body in try fake.handle(request, body) }
    }

    override func tearDownWithError() throws {
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: dir)
    }

    private var tokens: OAuthTokens {
        OAuthTokens(accessToken: "token-1", refreshToken: "r",
                    expiresAt: Fixture.t0.advanced(byMilliseconds: 86_400_000), email: "me@example.com")
    }

    private func makeSync(_ store: any TokenStoring) -> DriveSync {
        let auth = GoogleAuth(client: OAuthClient(id: "cid"), store: store,
                              http: HTTPClient(session: MockURLProtocol.session()), clock: { Fixture.t0 })
        let runner = GoogleDriveRunner(client: DriveClient(auth: auth), sleep: { _ in }, clock: { Fixture.t0 })
        let engine = SyncEngine(store: SyncQueueStore(url: dir.appendingPathComponent("support/sync-queue.json")),
                                runners: [.google: runner], clock: { Fixture.t0 })
        var settings = AnnotateSettings()
        settings.syncMode = .googleSignIn
        return DriveSync(settings: settings, drive: DriveSettings(), auth: auth, engine: engine)
    }

    private func makeSession() throws -> URL {
        let root = dir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try SessionSimulator.run(root: root, startedAt: UTCStamp("2026-12-17T04:48:59.120Z")!,
                                              title: "Keychain")
        let manifest = try SessionStore.load(folder: folder)
        try Data(repeating: 7, count: 1_000).write(to: folder.appendingPathComponent(manifest.recordings[0].file))
        return folder
    }

    func testALockedSignInWaitsForKeychainWithoutAnyDialog() async throws {
        let store = LockedTokenStore(tokens)
        let sync = makeSync(store)
        try await sync.engine.enqueue(folder: try makeSession(), destination: .google)
        let jobs = try await sync.engine.drain()

        XCTAssertEqual(jobs.map(\.state), [.waitingForKeychain])
        XCTAssertEqual(jobs.first?.lastError?.kind, .keychain)
        XCTAssertEqual(store.uiReads, 0, "a sync must never ask for the Keychain dialog")
        XCTAssertTrue(MockURLProtocol.requests.isEmpty)
        // Waiting jobs do not run again by themselves.
        let again = try await sync.engine.drain()
        XCTAssertTrue(again.isEmpty)
    }

    func testReportSaysNeedsAccessAndStaysSignedIn() async throws {
        let sync = makeSync(LockedTokenStore(tokens))
        let report = try await sync.syncReport()
        XCTAssertTrue(report.signedIn)
        XCTAssertEqual(report.keychain, .needsAccess)
        XCTAssertNil(report.account)
    }

    func testReportWithoutSignIn() async throws {
        let sync = makeSync(LockedTokenStore(nil))
        let report = try await sync.syncReport()
        XCTAssertFalse(report.signedIn)
        XCTAssertEqual(report.keychain, ControlSyncReport.KeychainAccess.none)
    }

    func testUnlockTakesOwnershipAndRunsTheWaitingJob() async throws {
        let store = LockedTokenStore(tokens)
        let sync = makeSync(store)
        try await sync.engine.enqueue(folder: try makeSession(), destination: .google)
        _ = try await sync.engine.drain()

        let unlocked = try await sync.unlockKeychain(takeOwnership: true)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(store.uiReads, 1)
        XCTAssertEqual(store.ownershipTaken, 1)
        let jobs = try await sync.engine.drain()
        XCTAssertEqual(jobs.map(\.state), [.done], "\(jobs.map(\.lastError))")

        // A new run of the program reads the item without a dialog now.
        let report = try await makeSync(store).syncReport()
        XCTAssertEqual(report.keychain, .ok)
        XCTAssertEqual(report.account, "me@example.com")
    }

    func testUnlockWithoutOwnershipKeepsTheItemWithItsOwner() async throws {
        let store = LockedTokenStore(tokens)
        let sync = makeSync(store)
        let unlocked = try await sync.unlockKeychain(takeOwnership: false)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(store.ownershipTaken, 0)
        // This run has the tokens cached.
        let report = try await sync.syncReport()
        XCTAssertEqual(report.keychain, .ok)
    }

    func testUnlockWithoutSignInReturnsFalse() async throws {
        let sync = makeSync(LockedTokenStore(nil))
        let unlocked = try await sync.unlockKeychain(takeOwnership: true)
        XCTAssertFalse(unlocked)
    }

    func testFileStoreDefaults() throws {
        let store = FileTokenStore(url: dir.appendingPathComponent("t.json"))
        XCTAssertFalse(store.hasTokens())
        try store.save(tokens)
        XCTAssertTrue(store.hasTokens())
        XCTAssertEqual(try store.load(allowUI: true), tokens)
        try store.takeOwnership(tokens)
        XCTAssertEqual(try store.load(), tokens)
    }

    func testKeychainErrorStatusesNeedUI() {
        #if canImport(Security)
        XCTAssertTrue(KeychainTokenStore.needsUI(errSecInteractionNotAllowed))
        XCTAssertTrue(KeychainTokenStore.needsUI(errSecAuthFailed))
        XCTAssertFalse(KeychainTokenStore.needsUI(errSecItemNotFound))
        XCTAssertFalse(KeychainTokenStore.needsUI(errSecSuccess))
        #endif
        XCTAssertEqual(KeychainTokenStore.keychainAccessError().kind, .keychain)
    }

    func testOnlyTheSameProgramReadsTheSecretWithoutADialog() {
        let app = "teamid:A2LAPWN3B9;id:app.annotate.Annotate"
        let cli = "teamid:A2LAPWN3B9;id:app.annotate.Annotate.cli"
        XCTAssertTrue(KeychainTokenStore.trusts(owner: app, writer: app), "a rebuild of the app")
        XCTAssertFalse(KeychainTokenStore.trusts(owner: app, writer: cli), "the CLI of the same team")
        XCTAssertFalse(KeychainTokenStore.trusts(owner: app, writer: nil), "ad hoc CLI")
        XCTAssertFalse(KeychainTokenStore.trusts(owner: nil, writer: app), "item from an older build")
        XCTAssertFalse(KeychainTokenStore.trusts(owner: "teamid:A2LAPWN3B9", writer: app), "tag of PR 50's first draft")
        XCTAssertFalse(KeychainTokenStore.trusts(owner: nil, writer: nil))
    }
}
