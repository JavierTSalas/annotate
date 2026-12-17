import AnnotateCore
import XCTest
@testable import AnnotateApp
@testable import AnnotateDrive

/// A sign-in that another program stored: a read without a dialog fails, a read with the
/// dialog works. It stands for the Keychain, so these tests never reach the real one.
final class GuardedTokenStore: TokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: OAuthTokens?
    private var owned = false
    private(set) var uiReads = 0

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
        owned = true
        self.tokens = tokens
    }
}

/// Sends nothing: it reads the sign-in as an upload does, then says that the session is in Drive.
struct SignInOnlyRunner: SyncJobRunning {
    let auth: GoogleAuth
    func run(job: SyncJob, plan: [SyncPlan.Item], recorder: SyncRecorder,
             progress: @escaping @Sendable (Double) -> Void) async throws -> String? {
        _ = try await auth.accessToken()
        return "https://drive.example/folder"
    }
}

/// Every request fails as it does without a network.
final class OfflineProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

/// The pages and "Sync now" with a Google sign-in that macOS guards.
final class SignInOKTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = tempFolder()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func tokens(expired: Bool = false) -> OAuthTokens {
        OAuthTokens(accessToken: "token-1", refreshToken: "r",
                    expiresAt: UTCStamp.now().advanced(byMilliseconds: expired ? -60_000 : 86_400_000), email: "me@example.com")
    }

    private func make(_ store: GuardedTokenStore, mode: AnnotateSettings.SyncMode = .googleSignIn) -> (DriveStorageBackend, DriveSync) {
        let auth = GoogleAuth(client: OAuthClient(id: "cid"), store: store)
        let engine = SyncEngine(store: SyncQueueStore(url: dir.appendingPathComponent("support/sync-queue.json")),
                                runners: [.google: SignInOnlyRunner(auth: auth)])
        var settings = AnnotateSettings()
        settings.syncMode = mode
        let sync = DriveSync(settings: settings, drive: DriveSettings(), auth: auth, engine: engine)
        return (DriveStorageBackend(sync: sync, policy: StoragePolicy(), root: dir.appendingPathComponent("sessions")), sync)
    }

    private func session(_ title: String, _ start: String) throws -> URL {
        let root = dir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try SessionSimulator.run(root: root, startedAt: try XCTUnwrap(UTCStamp(start)), title: title)
        let manifest = try SessionStore.load(folder: folder)
        try Data(repeating: 7, count: 1_000).write(to: folder.appendingPathComponent(manifest.recordings[0].file))
        return folder
    }

    func testSyncNowCountsOnlyTheSessionsThatReachedDrive() async throws {
        let store = GuardedTokenStore(tokens())
        let (backend, sync) = make(store)
        let folders = [try session("One", "2026-12-17T04:48:59.120Z"), try session("Two", "2026-12-17T05:48:59.120Z")]

        var state = await backend.signIn()
        XCTAssertEqual(state, .needsOK)
        // Without the OK a run sends nothing. The count before said "Synced 2 sessions" here.
        var run = try await backend.syncAll(folders: folders)
        XCTAssertEqual(run, SyncRun(needOK: 2))
        XCTAssertEqual(run?.message, "2 sessions wait for your OK to read the Google sign-in.")
        XCTAssertEqual(store.uiReads, 0, "no page and no sync opens the dialog of macOS")

        // What Allow does after "Continue": one read with the dialog, and Annotate owns the sign-in.
        let unlocked = try await sync.unlockKeychain(takeOwnership: true)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(store.uiReads, 1)
        state = await backend.signIn()
        XCTAssertEqual(state, .ok)
        run = try await backend.syncAll(folders: [])
        XCTAssertEqual(run, SyncRun(synced: 2))
        run = try await backend.syncAll(folders: [])
        XCTAssertEqual(run?.message, "Everything is synced.")
        XCTAssertEqual(store.uiReads, 1)
    }

    func testAnOKFromAnotherPageWakesTheSessionsThatWaited() async throws {
        let store = GuardedTokenStore(tokens())
        let (backend, _) = make(store)
        _ = try await backend.syncAll(folders: [try session("One", "2026-12-17T04:48:59.120Z")])
        // The calendar asked, and the person said yes: the list of uploads does not know it yet.
        try store.takeOwnership(tokens())
        let run = try await backend.syncAll(folders: [])
        XCTAssertEqual(run, SyncRun(synced: 1))
        XCTAssertEqual(store.uiReads, 0)
    }

    func testThePageShowsAllowOnlyForASignInThatWaitsForAnOK() async throws {
        var state = await make(GuardedTokenStore(nil)).0.signIn()
        XCTAssertEqual(state, GoogleSignInState.none, "no sign-in at all: nothing to allow")
        // The folder of Google Drive for desktop uses no sign-in.
        let store = GuardedTokenStore(tokens())
        state = await make(store, mode: .driveFolder).0.signIn()
        XCTAssertEqual(state, .ok)
        XCTAssertEqual(store.uiReads, 0)
    }

    @MainActor
    func testTheStoragePageReadsTheStateWithoutADialog() async throws {
        let store = GuardedTokenStore(tokens())
        let model = StorageModel(backend: make(store).0, settings: SettingsStore(url: dir.appendingPathComponent("settings.json")),
                                 root: dir.appendingPathComponent("sessions"))
        _ = try session("One", "2026-12-17T04:48:59.120Z")
        await model.load()
        XCTAssertEqual(model.signIn, .needsOK)
        XCTAssertEqual(store.uiReads, 0)
    }

    // MARK: Calendar

    private func calendarProblem(_ access: GoogleCalendarAccess) async -> CalendarModel.Problem? {
        do {
            _ = try await access.token()
            return nil
        } catch {
            return error as? CalendarModel.Problem
        }
    }

    func testTheCalendarTellsALockedSignInFromNoSignIn() async throws {
        let store = GuardedTokenStore(tokens())
        let locked = GoogleCalendarAccess(given: GoogleAuth(client: OAuthClient(id: "cid"), store: store))
        var problem = await calendarProblem(locked)
        XCTAssertEqual(problem, .locked)
        XCTAssertEqual(store.uiReads, 0, "reading the calendar never opens the dialog of macOS")

        problem = await calendarProblem(GoogleCalendarAccess(given: GoogleAuth(client: OAuthClient(id: "cid"), store: GuardedTokenStore(nil))))
        XCTAssertEqual(problem, .notConnected)

        // After the OK, a new reader of the same sign-in gets the token, with no dialog.
        try store.takeOwnership(tokens())
        let token = try await GoogleCalendarAccess(given: GoogleAuth(client: OAuthClient(id: "cid"), store: store)).token()
        XCTAssertEqual(token, "token-1")
        XCTAssertEqual(store.uiReads, 0)
    }

    func testASignInWithoutTheCalendarIsNotConnected() async throws {
        let store = GuardedTokenStore(nil)
        var drive = tokens()
        drive.scope = "https://www.googleapis.com/auth/drive.file"
        try store.takeOwnership(drive)
        let problem = await calendarProblem(GoogleCalendarAccess(given: GoogleAuth(client: OAuthClient(id: "cid"), store: store)))
        XCTAssertEqual(problem, .notConnected, "Connect Google Calendar adds the calendar to the sign-in")
    }

    func testWithoutANetworkTheCalendarIsStillConnected() async throws {
        let store = GuardedTokenStore(nil)
        try store.takeOwnership(tokens(expired: true))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineProtocol.self]
        let auth = GoogleAuth(client: OAuthClient(id: "cid"), store: store, http: HTTPClient(session: URLSession(configuration: config)))
        do {
            _ = try await GoogleCalendarAccess(given: auth).token()
            XCTFail("the sign-in is too old to use without Google")
        } catch {
            XCTAssertNil(error as? CalendarModel.Problem, "offline is not 'not connected': \(error)")
        }
    }
}
