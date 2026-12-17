import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

final class StorageManagerTests: XCTestCase {
    private var dir: URL!
    private var rootBefore: String?
    private let started = UTCStamp("2026-10-01T10:00:00.000Z")!
    private let now = UTCStamp("2026-12-17T10:00:00.000Z")!

    override func setUpWithError() throws {
        dir = try Fixture.tempDir("storage")
        MockURLProtocol.reset()
        // Each test has a sessions folder of its own, which the variable of a test run overrides.
        rootBefore = ProcessInfo.processInfo.environment["ANNOTATE_SESSIONS_ROOT"]
        unsetenv("ANNOTATE_SESSIONS_ROOT")
    }

    override func tearDownWithError() throws {
        if let rootBefore { setenv("ANNOTATE_SESSIONS_ROOT", rootBefore, 1) }
        try? FileManager.default.removeItem(at: dir)
    }

    private func mkdir(_ path: String) throws -> URL {
        let url = dir.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func auth() throws -> GoogleAuth {
        let store = FileTokenStore(url: dir.appendingPathComponent("tokens.json"))
        try store.save(OAuthTokens(accessToken: "t", refreshToken: "r",
                                   expiresAt: Fixture.t0.advanced(byMilliseconds: 86_400_000 * 400)))
        return GoogleAuth(client: OAuthClient(id: "cid"), store: store,
                          http: HTTPClient(session: MockURLProtocol.session()), clock: { Fixture.t0 })
    }

    /// The agent demo is a made-up meeting: it goes to no Drive and counts in no total.
    func testTheDemoNeverSyncsAndNeverCounts() async throws {
        let (manager, folder, _) = try await syncedDriveFolderSession()
        let before = try await manager.report()
        let demo = try DemoSession.add(root: folder.deletingLastPathComponent())
        let after = try await manager.report()
        XCTAssertEqual(after, before)
        let engine = await manager.sync.engine
        do {
            try await engine.enqueue(folder: demo, destination: .driveFolder)
            XCTFail("the demo went into the queue")
        } catch let error as SyncFailure { XCTAssertEqual(error.kind, .permanent) }
        let queue = try await engine.queue()
        XCTAssertFalse(queue.jobs.contains { $0.folderPath == demo.path })
    }

    /// An old session with a 200 KB recording, synced to a fake Drive-for-desktop folder.
    private func syncedDriveFolderSession() async throws -> (StorageManager, URL, String) {
        let root = try mkdir("sessions")
        let folder = try SessionSimulator.run(root: root, startedAt: started, title: "Old call")
        let recording = try SessionStore.load(folder: folder).recordings[0].file
        try Data((0..<200_000).map { UInt8($0 % 251) }).write(to: folder.appendingPathComponent(recording))
        _ = try mkdir("home/Library/CloudStorage/GoogleDrive-a@b.com/My Drive")
        let engine = SyncEngine(store: SyncQueueStore(url: dir.appendingPathComponent("support/sync-queue.json")),
                                runners: [.driveFolder: DriveFolderRunner(home: dir.appendingPathComponent("home"))],
                                clock: { Fixture.t0 })
        try await engine.enqueue(folder: folder, destination: .driveFolder)
        let jobs = try await engine.drain()
        XCTAssertEqual(jobs.map(\.state), [.done])
        var settings = AnnotateSettings()
        settings.syncMode = .driveFolder
        settings.sessionsRoot = root.path
        let sync = DriveSync(settings: settings, drive: DriveSettings(), auth: try auth(), engine: engine)
        let now = self.now
        return (StorageManager(sync: sync, clock: { now }), folder, recording)
    }

    func testOffloadAndFetchInDriveFolderMode() async throws {
        let (manager, folder, recording) = try await syncedDriveFolderSession()
        let before = try FileFingerprint(of: folder.appendingPathComponent(recording))

        let report = try await manager.report()
        XCTAssertEqual(report.sessions.count, 1)
        let session = try XCTUnwrap(report.sessions.first)
        XCTAssertTrue(session.isOld)
        XCTAssertEqual(session.syncState, .done)
        XCTAssertEqual(session.reclaimableBytes, 200_000)
        XCTAssertEqual(session.files.filter(\.reclaimable).map(\.path), [recording])
        XCTAssertEqual(session.files.first { $0.path == recording }?.kind, .recording)
        XCTAssertEqual(session.files.first { $0.path == "SESSION.md" }?.kind, .text)

        let result = try await manager.offload(session: folder)
        XCTAssertEqual(result.offloaded, [recording])
        XCTAssertEqual(result.freedBytes, 200_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(recording).path))
        XCTAssertEqual(OffloadManifest.load(folder: folder).files[recording]?.fingerprint, before)
        XCTAssertTrue(SessionVerifier.verify(folder: folder).isValid, "\(SessionVerifier.verify(folder: folder).issues)")
        let after = try await manager.report()
        XCTAssertEqual(after.totalOffloadedBytes, 200_000)
        XCTAssertEqual(after.sessions.first?.files.first { $0.path == recording }?.location, .offloaded)

        let fetched = try await manager.fetch(session: folder)
        XCTAssertEqual(fetched, [recording])
        XCTAssertEqual(try FileFingerprint(of: folder.appendingPathComponent(recording)), before,
                       "the old modification time comes back, so the sync does not upload again")
        XCTAssertTrue(OffloadManifest.load(folder: folder).files.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: OffloadManifest.url(in: folder).path))
    }

    func testRecentSessionStaysWithoutForce() async throws {
        let (manager, folder, recording) = try await syncedDriveFolderSession()
        await manager.setPolicy(StoragePolicy(keepDays: 365))
        let none = try await manager.offload(session: folder)
        XCTAssertTrue(none.offloaded.isEmpty)
        let named = try await manager.offload(session: folder, paths: [recording])
        XCTAssertNotNil(named.skipped[recording])
        let forced = try await manager.offload(session: folder, paths: [recording], force: true)
        XCTAssertEqual(forced.offloaded, [recording])
    }

    func testChangedFileStays() async throws {
        let (manager, folder, recording) = try await syncedDriveFolderSession()
        try Data(repeating: 7, count: 10).write(to: folder.appendingPathComponent(recording))
        let result = try await manager.offload(session: folder)
        XCTAssertTrue(result.offloaded.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(recording).path))
    }

    func testGoogleModeChecksDriveMD5() async throws {
        let root = try mkdir("gsessions")
        let folder = try SessionSimulator.run(root: root, startedAt: started, title: "Old call")
        let recording = try SessionStore.load(folder: folder).recordings[0].file
        let content = Data((0..<100_000).map { UInt8($0 % 13) })
        try content.write(to: folder.appendingPathComponent(recording))
        let md5 = try StorageManager.md5(of: folder.appendingPathComponent(recording))

        let store = SyncQueueStore(url: dir.appendingPathComponent("gsupport/sync-queue.json"))
        let fp = try FileFingerprint(of: folder.appendingPathComponent(recording))
        try store.update { q in
            let id = q.enqueue(folder: folder, destination: .google, now: Fixture.t0)
            q.fileSynced(id, path: recording, file: SyncedFile(fingerprint: fp, remoteId: "REC"), now: Fixture.t0)
            q.succeeded(id, link: "https://drive.google.com/drive/folders/S", now: Fixture.t0)
        }
        let goodMD5 = md5
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/drive/v3/files/REC" {
                if request.url?.query?.contains("alt=media") == true {
                    return (206, ["Content-Range": "bytes 0-99999/100000"], content)
                }
                return (200, [:], Fixture.json(["id": "REC", "name": "r.mp4", "size": "100000", "md5Checksum": goodMD5]))
            }
            return (404, [:], Data())
        }
        var settings = AnnotateSettings()
        settings.syncMode = .googleSignIn
        settings.sessionsRoot = root.path
        let engine = SyncEngine(store: store, runners: [:], clock: { Fixture.t0 })
        let sync = DriveSync(settings: settings, drive: DriveSettings(), auth: try auth(), engine: engine)
        let now = self.now
        let manager = StorageManager(sync: sync, clock: { now })

        let result = try await manager.offload(session: folder)
        XCTAssertEqual(result.offloaded, [recording], "\(result.skipped)")
        XCTAssertEqual(OffloadManifest.load(folder: folder).files[recording]?.md5, md5)
        XCTAssertEqual(manager.streamLink(session: folder, path: recording)?.absoluteString,
                       "https://drive.google.com/file/d/REC/view")

        let fetched = try await manager.fetch(session: folder)
        XCTAssertEqual(fetched, [recording])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(recording)), content)
    }

    func testGoogleModeKeepsFileWhenMD5Differs() async throws {
        let root = try mkdir("bsessions")
        let folder = try SessionSimulator.run(root: root, startedAt: started, title: "Old call")
        let recording = try SessionStore.load(folder: folder).recordings[0].file
        try Data(repeating: 1, count: 5000).write(to: folder.appendingPathComponent(recording))
        let store = SyncQueueStore(url: dir.appendingPathComponent("bsupport/sync-queue.json"))
        let fp = try FileFingerprint(of: folder.appendingPathComponent(recording))
        try store.update { q in
            let id = q.enqueue(folder: folder, destination: .google, now: Fixture.t0)
            q.fileSynced(id, path: recording, file: SyncedFile(fingerprint: fp, remoteId: "REC"), now: Fixture.t0)
            q.succeeded(id, link: nil, now: Fixture.t0)
        }
        MockURLProtocol.reset { _, _ in
            (200, [:], Fixture.json(["id": "REC", "name": "r.mp4", "size": "5000", "md5Checksum": "00"]))
        }
        var settings = AnnotateSettings()
        settings.syncMode = .googleSignIn
        let sync = DriveSync(settings: settings, drive: DriveSettings(), auth: try auth(),
                             engine: SyncEngine(store: store, runners: [:], clock: { Fixture.t0 }))
        let now = self.now
        let result = try await StorageManager(sync: sync, root: root, clock: { now }).offload(session: folder)
        XCTAssertTrue(result.offloaded.isEmpty)
        XCTAssertNotNil(result.skipped[recording])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(recording).path))
    }
}
