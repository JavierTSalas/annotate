import AnnotateCore
import AnnotateDrive
import AppKit
import SwiftUI
import XCTest
@testable import AnnotateApp

/// The line of the Storage page after a sync. The person saw "Everything is synced." beside
/// the button "Sync 11 now": Allow had sent what waited, the run found nothing new, and
/// eleven sessions had never been sent to Drive.
@MainActor
final class StorageLineTests: XCTestCase {
    private var root: URL!
    private var settings: SettingsStore!

    override func setUp() async throws {
        root = tempFolder()
        setenv("ANNOTATE_SETTINGS_FILE", root.appendingPathComponent("settings.json").path, 1)
        settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func settled(_ model: StorageModel) async throws {
        try await Task.sleep(for: .milliseconds(10))
        for _ in 0..<300 where model.busy["sync"] != nil { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// The page showed "Zero KB" beside "175.5 MB". Each size is a number.
    func testSizesAreNumbersAlsoWhenTheyAreZero() {
        XCTAssertFalse(StorageModel.bytes(0).contains("Zero"), StorageModel.bytes(0))
        XCTAssertTrue(StorageModel.bytes(0).hasPrefix("0"), StorageModel.bytes(0))
        XCTAssertTrue(StorageModel.bytes(9_200_000).hasSuffix("MB"), StorageModel.bytes(9_200_000))
    }

    func testTheLineCountsTheSessionsThatAreNotInDrive() {
        XCTAssertEqual(SyncRun().message(notInDrive: 0), "Everything is synced.")
        XCTAssertEqual(SyncRun().message(notInDrive: 11), "11 sessions are not in Drive yet.")
        XCTAssertEqual(SyncRun().message(notInDrive: 1), "1 session is not in Drive yet.")
        XCTAssertEqual(SyncRun(synced: 3).message(notInDrive: 8), "Synced 3 sessions. 8 more are not in Drive yet.")
        XCTAssertEqual(SyncRun(synced: 3, failed: 1).message(notInDrive: 1), "Synced 3 sessions. 1 session did not sync. Try again. 1 more is not in Drive yet.")
        XCTAssertEqual(SyncRun(synced: 2).message(notInDrive: 0), "Synced 2 sessions.")
    }

    /// The case of the person: eight sessions in Drive, eleven never sent, and Allow finds nothing new.
    func testAllowNeverSaysThatAllIsSyncedBesideSyncElevenNow() async throws {
        let backend = ChangingStorage(done: 8, neverSent: 11)
        let model = StorageModel(backend: backend, settings: settings, root: root)
        await model.load()
        XCTAssertEqual(model.unsynced.count, 11)

        model.allow()
        try await settled(model)
        XCTAssertEqual(backend.calls, ["allow", "sync 0"])
        XCTAssertEqual(model.notice, "11 sessions are not in Drive yet.")
        XCTAssertEqual(model.unsynced.count, 11, "the button reads Sync 11 now")

        // "Sync 11 now" sends them. Now the line and the button agree that nothing is left.
        model.syncAll()
        try await settled(model)
        XCTAssertEqual(backend.calls.last, "sync 11")
        XCTAssertEqual(model.notice, "Synced 11 sessions.")
        XCTAssertTrue(model.unsynced.isEmpty)
        model.syncAll()
        try await settled(model)
        XCTAssertEqual(model.notice, "Everything is synced.")
    }

    func testAnOldLineGoesWhenASessionIsNotInDrive() async throws {
        let backend = ChangingStorage(done: 2, neverSent: 0)
        let model = StorageModel(backend: backend, settings: settings, root: root)
        await model.load()
        model.syncAll()
        try await settled(model)
        XCTAssertEqual(model.notice, "Everything is synced.")
        // A new recording did not reach Drive. The page reads the folders again.
        backend.add(state: nil)
        await model.load()
        XCTAssertEqual(model.unsynced.count, 1)
        XCTAssertNil(model.notice, "the old line would stand beside Sync 1 now")
        // Another line stays: it says nothing about all sessions.
        backend.add(state: "failed")
        await model.load()
        XCTAssertEqual(model.unsynced.count, 2)
        model.syncAll()
        try await settled(model)
        XCTAssertEqual(model.notice, "Synced 2 sessions.")
        await model.load()
        XCTAssertEqual(model.notice, "Synced 2 sessions.")
    }

    /// The review pictures of build 433: a row with no button (a session that is not in Drive
    /// yet) had its columns 164 points further right than the rows above it. The place of the
    /// button is kept when a row has none, so the columns of all rows stand in line.
    func testARowWithNoButtonKeepsItsColumns() async throws {
        let report = try await ChangingStorage(done: 1, neverSent: 1).report()
        let synced = try XCTUnwrap(report.sessions.first), notSent = try XCTUnwrap(report.sessions.last)
        XCTAssertEqual(synced.syncState, .done)
        XCTAssertNil(notSent.syncState)
        func width(_ storage: SessionStorage, narrow: Bool) -> CGFloat {
            let row = StorageRow(storage: storage, keepDays: 30, narrow: narrow, progress: nil,
                                 onOpen: {}, onFree: {}, onDownload: {}, onCancel: {})
            return NSHostingView(rootView: row.fixedSize()).fittingSize.width
        }
        for narrow in [false, true] {
            // "Not synced" is the longer word, so the row with no button is never the shorter one.
            XCTAssertGreaterThanOrEqual(width(notSent, narrow: narrow), width(synced, narrow: narrow) - 1,
                                        "narrow \(narrow): the row with no button lost the column of the button")
        }
    }

    func testThePageShowsTheLineBesideTheButton() async throws {
        let backend = ChangingStorage(done: 8, neverSent: 11)
        let library = LibraryModel(library: SessionLibrary(root: root, syncQueueURL: nil),
                                   defaults: UserDefaults(suiteName: "annotate.tests.\(UUID().uuidString)")!)
        let state = SessionsState(library: library, settings: settings, calendarAccess: nil, storageBackend: backend,
                                  background: false, dictionaryStore: nil)
        await state.storage.load()
        state.storage.allow()
        try await settled(state.storage)
        state.show(.storage)
        for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let png = try SessionsWindowTests.png(SessionsWindowTests.host(SessionsRootView(state: state), appearance: appearance))
            XCTAssertLessThan(try SessionsWindowTests.holes(png), 0.02, look)
            guard let dir = ProcessInfo.processInfo.environment["ANNOTATE_SNAPSHOT_DIR"] else { continue }
            let url = URL(fileURLWithPath: dir).appendingPathComponent("storage-not-in-drive-\(look).png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: url)
        }
    }
}

/// A Storage backend whose sessions change: "Sync now" sends the ones it gets, and a test adds more.
final class ChangingStorage: StorageBackend, @unchecked Sendable {
    private let lock = NSLock()
    /// The sync state of each session, by its number. Nil: never sent.
    private var states: [String?]
    private var log: [String] = []

    init(done: Int, neverSent: Int) {
        states = Array(repeating: "done", count: done) + Array(repeating: nil, count: neverSent)
    }

    var calls: [String] { lock.withLock { log } }
    func add(state: String?) { lock.withLock { states.append(state) } }

    func report() async throws -> StorageReport {
        let sessions = lock.withLock { states }.enumerated().map { n, state in
            """
            {"session_id":"s\(n)","folder":"/tmp/annotate-test/s\(n)","title":"Session \(n + 1)","started_at":"2026-12-17T04:00:00.000Z",
             "age_days":0,"is_old":false,"local_bytes":9200000,"offloaded_bytes":0,"reclaimable_bytes":0,
             \(state.map { "\"sync_state\":\"\($0)\"," } ?? "")
             "files":[{"path":"recording.mp4","size":9200000,"kind":"recording","location":"\(state == "done" ? "local" : "local_not_synced")","reclaimable":false}]}
            """
        }
        let json = """
        {"policy":{"keep_days":30,"min_file_bytes":20971520,"auto_offload":true},
         "total_local_bytes":175500000,"total_offloaded_bytes":0,"reclaimable_bytes":0,
         "sessions":[\(sessions.joined(separator: ","))]}
        """
        return try AnnotateJSON.decoder().decode(StorageReport.self, from: Data(json.utf8))
    }

    func syncAll(folders: [URL]) async throws -> SyncRun? {
        lock.withLock {
            log.append("sync \(folders.count)")
            for folder in folders {
                if let n = Int(folder.lastPathComponent.dropFirst()), states.indices.contains(n) { states[n] = "done" }
            }
        }
        // Only what this run sent counts. A run with no folders finds nothing new.
        return SyncRun(synced: folders.count)
    }

    func signIn() async -> GoogleSignInState { .ok }
    func allow() async -> Bool {
        lock.withLock { log.append("allow") }
        return true
    }

    func offload(session: URL, force: Bool) async throws -> OffloadResult { try FakeStorage.freedB() }
    func autoOffload() async -> [OffloadResult] { [] }
    func fetch(session: URL, paths: [String]?, progress: @escaping @Sendable (Double) -> Void) async throws -> [String] { [] }
    func streamLink(session: URL, path: String) -> URL? { nil }
    func stream(session: URL, path: String) -> RangeCache? { nil }
    func setPolicy(_ policy: StoragePolicy) async {}
}
