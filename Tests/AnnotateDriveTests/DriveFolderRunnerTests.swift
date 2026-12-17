import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

final class DriveFolderRunnerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try Fixture.tempDir("drivefolder")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    private func mkdir(_ path: String) throws -> URL {
        let url = dir.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testLocateFindsMyDrive() throws {
        let home = try mkdir("home")
        XCTAssertNil(DriveFolderRunner.locate(home: home).flatMap { $0.path.hasPrefix(home.path) ? $0 : nil })
        let myDrive = try mkdir("home/Library/CloudStorage/GoogleDrive-a@b.com/My Drive")
        try mkdir("home/Library/CloudStorage/GoogleDrive-a@b.com/Shared drives")
        try mkdir("home/Library/CloudStorage/Dropbox")
        XCTAssertEqual(DriveFolderRunner.locate(home: home)?.standardizedFileURL.path, myDrive.standardizedFileURL.path)
    }

    func testLocateFindsATranslatedMyDrive() throws {
        let home = try mkdir("home2")
        let miUnidad = try mkdir("home2/Library/CloudStorage/GoogleDrive-c@d.com/Mi unidad")
        try mkdir("home2/Library/CloudStorage/GoogleDrive-c@d.com/Shared drives")
        XCTAssertEqual(DriveFolderRunner.locate(home: home)?.standardizedFileURL.path, miUnidad.standardizedFileURL.path)
    }

    func testCopiesTheSessionAndSkipsUnchangedFiles() async throws {
        let root = try mkdir("sessions")
        let folder = try SessionSimulator.run(root: root, startedAt: UTCStamp("2026-12-17T04:48:59.120Z")!,
                                              title: "Weekly sync")
        let manifest = try SessionStore.load(folder: folder)
        try Data((0..<50_000).map { UInt8($0 % 251) }).write(to: folder.appendingPathComponent(manifest.recordings[0].file))
        let myDrive = try mkdir("home/Library/CloudStorage/GoogleDrive-a@b.com/My Drive")
        let queue = SyncQueueStore(url: dir.appendingPathComponent("support/sync-queue.json"))
        let engine = SyncEngine(store: queue, runners: [.driveFolder: DriveFolderRunner(home: dir.appendingPathComponent("home"))],
                                clock: { Fixture.t0 })

        let id = try await engine.enqueue(folder: folder, destination: .driveFolder)
        let jobs = try await engine.drain()
        XCTAssertEqual(jobs.map(\.state), [.done], "\(jobs.map(\.lastError))")

        let target = myDrive.appendingPathComponent("Annotate/\(folder.lastPathComponent)", isDirectory: true)
        XCTAssertEqual(jobs.first?.link, target.absoluteString)
        let plan = try SyncPlan.items(in: folder)
        for item in plan {
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(item.path)),
                           try Data(contentsOf: folder.appendingPathComponent(item.path)), item.path)
        }
        let all = FileManager.default.enumerator(at: target, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        XCTAssertFalse(all.contains { $0.lastPathComponent.hasSuffix("annotate-partial") })

        // Mark the copies, then sync again: nothing is copied.
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        for item in plan {
            try FileManager.default.setAttributes([.modificationDate: old],
                                                  ofItemAtPath: target.appendingPathComponent(item.path).path)
        }
        try await engine.enqueue(folder: folder, destination: .driveFolder)
        let again = try await engine.drain()
        XCTAssertEqual(again.map(\.state), [.done])
        for item in plan {
            let date = try FileManager.default.attributesOfItem(atPath: target.appendingPathComponent(item.path).path)[.modificationDate] as? Date
            XCTAssertEqual(date, old, "\(item.path) was copied again")
        }

        // A changed file replaces the copy.
        let markdown = folder.appendingPathComponent("SESSION.md")
        try (String(contentsOf: markdown, encoding: .utf8) + "\nMore\n").write(to: markdown, atomically: true, encoding: .utf8)
        try await engine.enqueue(folder: folder, destination: .driveFolder)
        _ = try await engine.drain()
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("SESSION.md")), try Data(contentsOf: markdown))
        XCTAssertEqual(try queue.load().job(id)?.state, .done)
    }

    func testChosenSharedFolderAndMissingDrive() async throws {
        let root = try mkdir("sessions2")
        let folder = try SessionSimulator.run(root: root, startedAt: UTCStamp("2026-12-17T04:48:59.120Z")!, title: "Shared")
        let shared = try mkdir("elsewhere/Team sessions")
        let queue = SyncQueueStore(url: dir.appendingPathComponent("support2/sync-queue.json"))
        let chosen = SyncEngine(store: queue, runners: [.driveFolder: DriveFolderRunner(folder: shared)], clock: { Fixture.t0 })
        try await chosen.enqueue(folder: folder, destination: .driveFolder)
        let jobs = try await chosen.drain()
        XCTAssertEqual(jobs.map(\.state), [.done])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: shared.appendingPathComponent("\(folder.lastPathComponent)/SESSION.md").path))

        let emptyHome = try mkdir("nohome")
        let missing = SyncEngine(store: SyncQueueStore(url: dir.appendingPathComponent("support3/q.json")),
                                 runners: [.driveFolder: DriveFolderRunner(home: emptyHome)], clock: { Fixture.t0 })
        try await missing.enqueue(folder: folder, destination: .driveFolder)
        let failed = try await missing.drain()
        XCTAssertEqual(failed.first?.state, .failed)
        XCTAssertEqual(failed.first?.lastError?.kind, .permanent)
    }

    func testPullCopiesCompleteSessionsOnly() throws {
        let shared = try mkdir("shared/Annotate")
        let session = try SessionSimulator.run(root: shared, startedAt: UTCStamp("2026-12-17T04:48:59.120Z")!, title: "Team")
        try mkdir("shared/Annotate/2026-12-18T00-00-00Z uploading")
        let local = dir.appendingPathComponent("local", isDirectory: true)
        let puller = SessionPuller(source: shared, destination: local)

        let first = try puller.pull()
        XCTAssertEqual(first.copied, [session.lastPathComponent])
        XCTAssertEqual(first.skipped, ["2026-12-18T00-00-00Z uploading"])
        let copy = local.appendingPathComponent(session.lastPathComponent, isDirectory: true)
        XCTAssertTrue(SessionVerifier.verify(folder: copy).isValid)

        XCTAssertEqual(try puller.pull().unchanged, [session.lastPathComponent])

        let md = session.appendingPathComponent("SESSION.md")
        try Data("changed\n".utf8).write(to: md)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: md.path)
        XCTAssertEqual(try puller.pull().updated, [session.lastPathComponent])
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("SESSION.md"), encoding: .utf8), "changed\n")
    }
}
