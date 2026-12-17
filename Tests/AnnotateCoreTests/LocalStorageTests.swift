import Foundation
import XCTest
@testable import AnnotateCore

final class LocalStorageTests: XCTestCase {
    func testPolicy() {
        let policy = StoragePolicy()
        let start = UTCStamp("2026-11-01T00:00:00.000Z")!
        XCTAssertFalse(policy.isOld(startedAt: start, now: UTCStamp("2026-11-30T00:00:00.000Z")!))
        XCTAssertTrue(policy.isOld(startedAt: start, now: UTCStamp("2026-12-02T00:00:00.000Z")!))
        XCTAssertTrue(policy.canOffload(path: "2026-11-01T00-00-00Z.mp4", size: 10))
        XCTAssertFalse(policy.canOffload(path: "moments/a.png", size: 10))
        XCTAssertTrue(policy.canOffload(path: "moments/a.png", size: 20 * 1024 * 1024))
    }

    func testSettings() throws {
        var s = AnnotateSettings()
        XCTAssertEqual(s.storagePolicy, StoragePolicy())
        try s.set(.storageKeepDays, to: "7")
        try s.set(.storageAutoOffload, to: "false")
        XCTAssertEqual(s.storagePolicy.keepDays, 7)
        XCTAssertFalse(s.storagePolicy.autoOffload)
        XCTAssertThrowsError(try s.set(.storageKeepDays, to: "0"))
    }

    func testManifestRoundTripAndVerifier() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("offload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try SessionSimulator.run(root: root, startedAt: UTCStamp("2026-10-01T10:00:00.000Z")!)
        let recording = try SessionStore.load(folder: folder).recordings[0].file
        let url = folder.appendingPathComponent(recording)
        let fp = try FileFingerprint(of: url)
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(SessionVerifier.verify(folder: folder).isValid)

        var manifest = OffloadManifest.load(folder: folder)
        XCTAssertTrue(manifest.files.isEmpty)
        manifest.files[recording] = OffloadedFile(fingerprint: fp, md5: "abc", destination: .google, remoteId: "R",
                                                  offloadedAt: UTCStamp("2026-12-17T00:00:00.000Z")!)
        try manifest.save(folder: folder)
        XCTAssertEqual(OffloadManifest.load(folder: folder), manifest)
        XCTAssertTrue(SessionVerifier.verify(folder: folder).isValid)
        XCTAssertFalse(try SyncPlan.items(in: folder).contains { $0.path == OffloadManifest.fileName },
                       "the manifest is hidden, so the sync never uploads it")

        manifest.files = [:]
        try manifest.save(folder: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: OffloadManifest.url(in: folder).path))
    }
}
