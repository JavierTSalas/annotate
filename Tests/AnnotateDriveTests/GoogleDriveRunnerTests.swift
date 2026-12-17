import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

final class GoogleDriveRunnerTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeDrive!
    private let chunk = 256 * 1024
    private let recordingSize: Int64 = 700_000

    override func setUpWithError() throws {
        dir = try Fixture.tempDir("drive")
        let fake = FakeDrive()
        fake.set { $0.recordingSize = 700_000 }
        self.fake = fake
        MockURLProtocol.reset { request, body in try fake.handle(request, body) }
    }

    override func tearDownWithError() throws {
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: dir)
    }

    /// A simulated session with a 700 KB recording: three chunks of 256 KiB.
    private func makeSession() throws -> (folder: URL, recording: URL) {
        let root = dir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try SessionSimulator.run(root: root, startedAt: UTCStamp("2026-12-17T04:48:59.120Z")!,
                                              title: "Weekly sync")
        let manifest = try SessionStore.load(folder: folder)
        let recording = folder.appendingPathComponent(manifest.recordings[0].file)
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<Int(recordingSize)).map { _ in UInt8.random(in: 0...255, using: &generator) }
        try Data(bytes).write(to: recording)
        return (folder, recording)
    }

    private var queueURL: URL { dir.appendingPathComponent("support/sync-queue.json") }

    private func makeEngine(maxChunkAttempts: Int = 6) throws -> SyncEngine {
        let store = FileTokenStore(url: dir.appendingPathComponent("support/tokens.json"))
        try store.save(OAuthTokens(accessToken: "token-1", refreshToken: "r",
                                   expiresAt: Fixture.t0.advanced(byMilliseconds: 86_400_000)))
        let auth = GoogleAuth(client: OAuthClient(id: "cid"), store: store,
                              http: HTTPClient(session: MockURLProtocol.session()), clock: { Fixture.t0 })
        let runner = GoogleDriveRunner(client: DriveClient(auth: auth), chunkSize: chunk,
                                       maxChunkAttempts: maxChunkAttempts, sleep: { _ in }, clock: { Fixture.t0 })
        return SyncEngine(store: SyncQueueStore(url: queueURL), runners: [.google: runner], clock: { Fixture.t0 })
    }

    private func chunkEvents(_ events: [String]) -> [String] { events.filter { $0.hasPrefix("chunk ") } }

    func testUploadsTheSessionInOrder() async throws {
        let (folder, recording) = try makeSession()
        let engine = try makeEngine()
        let id = try await engine.enqueue(folder: folder, destination: .google)
        let jobs = try await engine.drain()

        XCTAssertEqual(jobs.map(\.state), [.done], "\(jobs.map(\.lastError))")
        let job = try XCTUnwrap(jobs.first)
        let sessionFolder = try XCTUnwrap(job.remoteFolders[""])
        XCTAssertEqual(job.link, DriveClient.folderLink(id: sessionFolder))
        XCTAssertEqual(fake.path(ofFolder: sessionFolder), ["Annotate", folder.lastPathComponent])
        let moments = try XCTUnwrap(job.remoteFolders["moments"])
        XCTAssertEqual(fake.path(ofFolder: moments), ["Annotate", folder.lastPathComponent, "moments"])

        let plan = try SyncPlan.items(in: folder)
        let completed = fake.completed
        XCTAssertEqual(completed.count, plan.count)
        XCTAssertEqual(completed.first, "SESSION.md")
        XCTAssertEqual(completed.last, recording.lastPathComponent)
        XCTAssertEqual(fake.data(ofFileNamed: recording.lastPathComponent), try Data(contentsOf: recording))
        XCTAssertEqual(fake.data(ofFileNamed: "SESSION.md"),
                       try Data(contentsOf: folder.appendingPathComponent("SESSION.md")))
        let png = try XCTUnwrap(plan.first { $0.path.hasSuffix(".png") })
        XCTAssertEqual(fake.parent(ofFileNamed: (png.path as NSString).lastPathComponent), moments)
        XCTAssertEqual(chunkEvents(fake.events).filter { $0.hasSuffix("524288-699999") }.count, 1)

        // The queue file keeps the result.
        let saved = try XCTUnwrap(try SyncQueueStore(url: queueURL).load().job(id))
        XCTAssertEqual(saved.state, .done)
        XCTAssertEqual(saved.files.count, plan.count)
        XCTAssertNil(saved.inFlight)
        XCTAssertEqual(saved.progress(in: plan), 1)
    }

    func testResumesAfterANetworkLossInsideOneRun() async throws {
        let (folder, recording) = try makeSession()
        fake.set { $0.failOnceAtOffset = 262_144 }
        let engine = try makeEngine()
        try await engine.enqueue(folder: folder, destination: .google)
        let jobs = try await engine.drain()
        XCTAssertEqual(jobs.map(\.state), [.done], "\(jobs.map(\.lastError))")

        let events = fake.events
        let failIndex = try XCTUnwrap(events.firstIndex { $0.hasPrefix("fail ") && $0.hasSuffix(" 262144") })
        XCTAssertTrue(events[failIndex + 1].hasPrefix("status "), "After the loss the runner asks Drive first: \(events)")
        let session = events[failIndex].split(separator: " ")[1]
        let recordingChunks = chunkEvents(events).filter { $0.split(separator: " ")[1] == session }
        XCTAssertEqual(recordingChunks.map { String($0.split(separator: " ")[2]) },
                       ["0-262143", "262144-524287", "524288-699999"], "No byte is sent twice")
        XCTAssertEqual(fake.data(ofFileNamed: recording.lastPathComponent), try Data(contentsOf: recording))
    }

    func testResumesTheSameUploadAfterTheNetworkComesBack() async throws {
        let (folder, recording) = try makeSession()
        fake.set { $0.networkDown = true }
        let engine = try makeEngine(maxChunkAttempts: 2)
        let id = try await engine.enqueue(folder: folder, destination: .google)

        let first = try await engine.drain()
        let waiting = try XCTUnwrap(first.first)
        XCTAssertEqual(waiting.state, .waitingForNetwork, "\(String(describing: waiting.lastError))")
        let inFlight = try XCTUnwrap(waiting.inFlight)
        XCTAssertEqual(inFlight.path, recording.lastPathComponent)
        XCTAssertEqual(inFlight.confirmedBytes, 262_144)
        XCTAssertEqual(try SyncQueueStore(url: queueURL).load().job(id)?.inFlight, inFlight, "Saved for a relaunch")
        let starts = fake.events.filter { $0 == "start \(recording.lastPathComponent)" }.count
        XCTAssertEqual(starts, 1)
        let nothingDue = try await engine.drain()
        XCTAssertTrue(nothingDue.isEmpty, "A job that waits for the network does not run")

        fake.set { $0.networkDown = false }
        let mark = fake.events.count
        try await engine.networkAvailable()
        let second = try await engine.drain()
        XCTAssertEqual(second.map(\.state), [.done], "\(second.map(\.lastError))")

        let after = Array(fake.events[mark...])
        let session = inFlight.sessionUrl.replacingOccurrences(of: "https://upload.test/session/", with: "")
        XCTAssertEqual(after.first, "status \(session)", "The same upload session continues: \(after)")
        XCTAssertFalse(after.contains("start \(recording.lastPathComponent)"))
        XCTAssertEqual(chunkEvents(after), ["chunk \(session) 262144-524287", "chunk \(session) 524288-699999"])
        XCTAssertEqual(fake.data(ofFileNamed: recording.lastPathComponent), try Data(contentsOf: recording))
    }

    func testAChangedFileReplacesItsDriveVersion() async throws {
        let (folder, _) = try makeSession()
        let engine = try makeEngine()
        let id = try await engine.enqueue(folder: folder, destination: .google)
        let first = try await engine.drain()
        let fileId = try XCTUnwrap(first.first?.files["SESSION.md"]?.remoteId)
        let doneBefore = fake.completed.count

        let markdown = folder.appendingPathComponent("SESSION.md")
        var text = try String(contentsOf: markdown, encoding: .utf8)
        text += "\n## Transcript added\n"
        try text.write(to: markdown, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000_000)],
                                              ofItemAtPath: markdown.path)

        try await engine.enqueue(folder: folder, destination: .google)
        let second = try await engine.drain()
        XCTAssertEqual(second.map(\.state), [.done])
        XCTAssertTrue(fake.events.contains("patch \(fileId)"))
        XCTAssertEqual(Array(fake.completed[doneBefore...]), ["SESSION.md"])
        XCTAssertEqual(fake.item(fileId)?.data, try Data(contentsOf: markdown))
        XCTAssertEqual(try SyncQueueStore(url: queueURL).load().job(id)?.files["SESSION.md"]?.remoteId, fileId)
    }

    func testADeletedDriveFolderUploadsEverythingAgain() async throws {
        let (folder, _) = try makeSession()
        let engine = try makeEngine()
        try await engine.enqueue(folder: folder, destination: .google)
        let first = try await engine.drain()
        let oldFolder = try XCTUnwrap(first.first?.remoteFolders[""])
        fake.remove(oldFolder)
        let doneBefore = fake.completed.count

        try await engine.enqueue(folder: folder, destination: .google)
        let second = try await engine.drain()
        let job = try XCTUnwrap(second.first)
        XCTAssertEqual(job.state, .done)
        let newFolder = try XCTUnwrap(job.remoteFolders[""])
        XCTAssertNotEqual(newFolder, oldFolder)
        XCTAssertEqual(job.link, DriveClient.folderLink(id: newFolder))
        XCTAssertEqual(fake.completed.count - doneBefore, try SyncPlan.items(in: folder).count)
    }

    func testNotSignedInWaitsForSignIn() async throws {
        let (folder, _) = try makeSession()
        let store = FileTokenStore(url: dir.appendingPathComponent("support/none.json"))
        let auth = GoogleAuth(client: OAuthClient(id: "cid"), store: store,
                              http: HTTPClient(session: MockURLProtocol.session()), clock: { Fixture.t0 })
        let engine = SyncEngine(store: SyncQueueStore(url: queueURL),
                                runners: [.google: GoogleDriveRunner(client: DriveClient(auth: auth), sleep: { _ in },
                                                                     clock: { Fixture.t0 })],
                                clock: { Fixture.t0 })
        try await engine.enqueue(folder: folder, destination: .google)
        let jobs = try await engine.drain()
        XCTAssertEqual(jobs.first?.state, .waitingForSignIn)
        XCTAssertTrue(MockURLProtocol.requests.isEmpty)
    }

    func testMissingSessionFolderFailsForGood() async throws {
        let engine = try makeEngine()
        try await engine.enqueue(folder: dir.appendingPathComponent("gone", isDirectory: true), destination: .google)
        let jobs = try await engine.drain()
        XCTAssertEqual(jobs.first?.state, .failed)
        XCTAssertEqual(jobs.first?.lastError?.kind, .permanent)
    }

    func testQueuedSessionSyncReturnsTheLink() async throws {
        let (folder, _) = try makeSession()
        let sync = QueuedSessionSync(engine: try makeEngine(), destination: .google)
        let link = try await sync.sync(sessionFolder: folder) { _ in }
        XCTAssertEqual(link?.host, "drive.google.com")
    }
}
