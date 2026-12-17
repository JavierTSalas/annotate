import XCTest
@testable import AnnotateCore

final class SyncQueueTests: XCTestCase {
    private let t0 = UTCStamp("2026-12-17T05:00:00.000Z")!
    private let folder = URL(fileURLWithPath: "/tmp/Annotate/2026-12-17T04-48-59Z weekly-sync", isDirectory: true)

    private func at(_ seconds: Int64) -> UTCStamp { t0.advanced(byMilliseconds: seconds * 1000) }

    func testEnqueueRunSucceed() {
        var q = SyncQueue()
        let id = q.enqueue(folder: folder, destination: .google, now: t0)
        XCTAssertEqual(id, "2026-12-17T04-48-59Z weekly-sync|google")
        XCTAssertEqual(q.next(now: t0)?.id, id)
        XCTAssertEqual(q.nextWake(now: t0), t0)

        q.started(id, now: t0)
        XCTAssertNil(q.next(now: t0), "A running job is not offered again")
        q.fileSynced(id, path: "SESSION.md", file: SyncedFile(fingerprint: .init(size: 10, modifiedMs: 1), remoteId: "f1"), now: t0)
        q.succeeded(id, link: "https://drive.google.com/drive/folders/x", now: at(1))

        let job = q.job(id)!
        XCTAssertEqual(job.state, .done)
        XCTAssertEqual(job.files["SESSION.md"]?.remoteId, "f1")
        XCTAssertEqual(job.link, "https://drive.google.com/drive/folders/x")
        XCTAssertNil(q.next(now: at(100)))
        XCTAssertNil(q.nextWake(now: at(100)))
    }

    func testEnqueueTwiceKeepsOneJobAndWakesIt() {
        var q = SyncQueue()
        let id = q.enqueue(folder: folder, destination: .google, now: t0)
        q.started(id, now: t0)
        q.succeeded(id, link: nil, now: t0)
        q.enqueue(folder: folder, destination: .google, now: at(5))
        XCTAssertEqual(q.jobs.count, 1)
        XCTAssertEqual(q.job(id)?.state, .queued)
        XCTAssertEqual(q.job(id)?.enqueuedAt, t0, "The job keeps its place in line")

        q.enqueue(folder: folder, destination: .driveFolder, now: at(6))
        XCTAssertEqual(q.jobs.count, 2, "Each destination is its own job")
    }

    func testTransientFailureBacksOffThenGivesUp() {
        var q = SyncQueue(backoff: .init(baseMs: 5_000, maxMs: 60_000, maxAttempts: 4))
        let id = q.enqueue(folder: folder, destination: .google, now: t0)

        q.started(id, now: t0)
        q.failed(id, SyncFailure(.transient, "HTTP 503"), now: t0)
        XCTAssertEqual(q.job(id)?.state, .retrying)
        XCTAssertEqual(q.job(id)?.retryAt, at(5))
        XCTAssertNil(q.next(now: at(4)))
        XCTAssertEqual(q.nextWake(now: at(1)), at(5))
        XCTAssertEqual(q.next(now: at(5))?.id, id)

        q.started(id, now: at(5))
        q.failed(id, SyncFailure(.transient, "HTTP 503"), now: at(5))
        XCTAssertEqual(q.job(id)?.retryAt, at(15), "The delay doubles")

        q.started(id, now: at(15))
        q.failed(id, SyncFailure(.transient, "HTTP 503"), now: at(15))
        q.started(id, now: at(35))
        q.failed(id, SyncFailure(.transient, "HTTP 503"), now: at(35))
        XCTAssertEqual(q.job(id)?.state, .failed)
        XCTAssertNil(q.next(now: at(10_000)))

        q.retry(now: at(100))
        XCTAssertEqual(q.job(id)?.state, .queued)
        XCTAssertEqual(q.job(id)?.attempts, 0)
    }

    func testDestinationFromSettings() {
        XCTAssertNil(SyncDestination(.off))
        XCTAssertEqual(SyncDestination(.googleSignIn), .google)
        XCTAssertEqual(SyncDestination(.driveFolder), .driveFolder)
        for d in SyncDestination.allCases { XCTAssertEqual(SyncDestination(d.mode), d) }
    }

    func testBackoffIsCapped() {
        let b = SyncQueue.Backoff(baseMs: 5_000, maxMs: 900_000, maxAttempts: 100)
        XCTAssertEqual(b.delayMs(afterAttempt: 1), 5_000)
        XCTAssertEqual(b.delayMs(afterAttempt: 2), 10_000)
        XCTAssertEqual(b.delayMs(afterAttempt: 8), 640_000)
        XCTAssertEqual(b.delayMs(afterAttempt: 9), 900_000)
        XCTAssertEqual(b.delayMs(afterAttempt: 90), 900_000)
    }

    func testProgressResetsAttempts() {
        var q = SyncQueue()
        let id = q.enqueue(folder: folder, destination: .google, now: t0)
        q.started(id, now: t0)
        q.failed(id, SyncFailure(.transient, "timeout"), now: t0)
        XCTAssertEqual(q.job(id)?.attempts, 1)
        q.started(id, now: at(5))
        q.fileSynced(id, path: "a.json", file: SyncedFile(fingerprint: .init(size: 1, modifiedMs: 1)), now: at(6))
        XCTAssertEqual(q.job(id)?.attempts, 0)
    }

    func testKeychainWaitsForUnlockOnly() {
        var q = SyncQueue()
        let id = q.enqueue(folder: folder, destination: .google, now: t0)
        q.started(id, now: t0)
        q.failed(id, SyncFailure(.keychain, "needs Keychain access"), now: t0)
        XCTAssertEqual(q.job(id)?.state, .waitingForKeychain)
        XCTAssertEqual(LibrarySync(job: q.job(id)!).state, .waiting)
        XCTAssertNil(q.next(now: at(3600)))
        q.networkAvailable(now: at(3600))
        q.signedIn(now: at(3600))
        XCTAssertEqual(q.job(id)?.state, .waitingForKeychain)
        q.keychainUnlocked(now: at(3600))
        XCTAssertEqual(q.next(now: at(3600))?.id, id)
    }

    func testKeychainStateUsesSnakeCase() throws {
        let data = try AnnotateJSON.encoder(pretty: false).encode(SyncJob.State.waitingForKeychain)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "\"waiting_for_keychain\"")
    }

    func testOfflineWaitsForNetwork() {
        var q = SyncQueue()
        let id = q.enqueue(folder: folder, destination: .google, now: t0)
        q.started(id, now: t0)
        q.failed(id, SyncFailure(.offline, "The Internet connection appears to be offline."), now: t0)
        XCTAssertEqual(q.job(id)?.state, .waitingForNetwork)
        XCTAssertNil(q.next(now: at(3600)))
        XCTAssertNil(q.nextWake(now: at(3600)))
        q.networkAvailable(now: at(3600))
        XCTAssertEqual(q.next(now: at(3600))?.id, id)
    }

    func testAuthWaitsForSignIn() {
        var q = SyncQueue()
        let id = q.enqueue(folder: folder, destination: .google, now: t0)
        q.started(id, now: t0)
        q.failed(id, SyncFailure(.auth, "invalid_grant"), now: t0)
        XCTAssertEqual(q.job(id)?.state, .waitingForSignIn)
        q.networkAvailable(now: at(1))
        XCTAssertEqual(q.job(id)?.state, .waitingForSignIn, "The network alone does not help")
        q.signedIn(now: at(2))
        XCTAssertEqual(q.job(id)?.state, .queued)
    }

    func testPermanentFailureStops() {
        var q = SyncQueue()
        let id = q.enqueue(folder: folder, destination: .google, now: t0)
        q.started(id, now: t0)
        q.failed(id, SyncFailure(.permanent, "storageQuotaExceeded"), now: t0)
        XCTAssertEqual(q.job(id)?.state, .failed)
        XCTAssertEqual(q.job(id)?.lastError?.message, "storageQuotaExceeded")
    }

    func testRunningJobRecoversAfterRelaunchAndKeepsInFlightUpload() {
        var q = SyncQueue()
        let id = q.enqueue(folder: folder, destination: .google, now: t0)
        q.started(id, now: t0)
        let upload = InFlightUpload(path: "recording.mp4", fingerprint: .init(size: 1_000, modifiedMs: 5),
                                    sessionUrl: "https://upload.example/session/1", startedAt: t0, confirmedBytes: 512)
        q.uploadProgressed(id, upload: upload, now: t0)
        // The app quits here. The next launch:
        q.recoverAfterLaunch(now: at(60))
        XCTAssertEqual(q.job(id)?.state, .queued)
        XCTAssertEqual(q.job(id)?.inFlight, upload)
    }

    func testPendingAndProgress() {
        var job = SyncJob(sessionId: "s", folderPath: "/s", destination: .google, now: t0)
        let plan = [
            SyncPlan.Item(path: "SESSION.md", tier: .text, fingerprint: .init(size: 100, modifiedMs: 1)),
            SyncPlan.Item(path: "recording.mp4", tier: .recording, fingerprint: .init(size: 900, modifiedMs: 1)),
        ]
        XCTAssertEqual(job.pending(in: plan).map(\.path), ["SESSION.md", "recording.mp4"])
        XCTAssertEqual(job.progress(in: plan), 0)

        job.files["SESSION.md"] = SyncedFile(fingerprint: .init(size: 100, modifiedMs: 1))
        job.inFlight = InFlightUpload(path: "recording.mp4", fingerprint: .init(size: 900, modifiedMs: 1),
                                      sessionUrl: "u", startedAt: t0, confirmedBytes: 400)
        XCTAssertEqual(job.pending(in: plan).map(\.path), ["recording.mp4"])
        XCTAssertEqual(job.progress(in: plan), 0.5, accuracy: 0.0001)

        // The transcript step rewrote SESSION.md: it is pending again.
        let changed = [SyncPlan.Item(path: "SESSION.md", tier: .text, fingerprint: .init(size: 140, modifiedMs: 9))]
        XCTAssertEqual(job.pending(in: changed).map(\.path), ["SESSION.md"])
    }

    func testStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SyncQueueStore(url: dir.appendingPathComponent("sync-queue.json"))
        XCTAssertEqual(try store.load(), SyncQueue())
        let id = try store.update { q in q.enqueue(folder: folder, destination: .google, now: t0) }
        try store.update { q in q.failed(id, SyncFailure(.offline, "offline"), now: at(1)) }
        let loaded = try store.load()
        XCTAssertEqual(loaded.job(id)?.state, .waitingForNetwork)
        let text = try String(contentsOf: store.url, encoding: .utf8)
        XCTAssertTrue(text.contains("\"waiting_for_network\""))
        XCTAssertTrue(text.contains("\"folder_path\""))
    }
}

final class SyncPlanTests: XCTestCase {
    func testExampleSessionOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try SessionSimulator.run(root: root, startedAt: UTCStamp("2026-12-17T04:48:59.120Z")!,
                                              title: "Weekly sync")
        // A stray pending frame must not upload.
        let pending = folder.appendingPathComponent("moments/.pending", isDirectory: true)
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        try Data([1]).write(to: pending.appendingPathComponent("7.png"))
        // Raw per-source audio stays on the Mac.
        let raw = folder.appendingPathComponent("raw", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        try Data([1]).write(to: raw.appendingPathComponent("system.caf"))

        let items = try SyncPlan.items(in: folder)
        XCTAssertFalse(items.contains { $0.path.hasPrefix("raw/") })
        let paths = items.map(\.path)
        XCTAssertEqual(paths.first, "SESSION.md")
        XCTAssertEqual(paths.last, "recording_2026-12-17T04-49-00.120Z.mp4")
        XCTAssertFalse(paths.contains { $0.contains(".pending") })
        XCTAssertTrue(paths.contains("transcript.json"))
        XCTAssertTrue(paths.contains("moments/2026-12-17T04-49-06.720Z.png"))
        let tiers = items.map(\.tier)
        XCTAssertEqual(tiers, tiers.sorted(), "Text, then screenshots, then the recording")
        XCTAssertEqual(items.first { $0.path.hasSuffix(".png") }?.contentType, "image/png")
        XCTAssertEqual(items.last?.contentType, "video/mp4")
    }

    func testTiers() {
        XCTAssertEqual(SyncPlan.tier(forPath: "session.json"), .text)
        XCTAssertEqual(SyncPlan.tier(forPath: "events.jsonl"), .text)
        XCTAssertEqual(SyncPlan.tier(forPath: "moments/x.png"), .screenshot)
        XCTAssertEqual(SyncPlan.tier(forPath: "recording_x.MP4"), .recording)
        XCTAssertEqual(SyncPlan.contentType(forPath: "SESSION.md"), "text/markdown")
        XCTAssertEqual(SyncPlan.tier(forPath: "review.html"), .text)
        XCTAssertEqual(SyncPlan.tier(forPath: "review-data.js"), .text)
        XCTAssertEqual(SyncPlan.contentType(forPath: "review.html"), "text/html")
    }
}
