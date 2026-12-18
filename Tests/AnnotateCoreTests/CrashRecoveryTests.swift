import XCTest
@testable import AnnotateCore

final class CrashRecoveryTests: XCTestCase {
    private var root: URL!
    private let start = UTCStamp("2026-12-18T19:23:00.000Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-crash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A session that crashed 18 s into its recording: a start, a moment, no stop, a cut last line.
    private func crashedSession() throws -> (folder: URL, file: String) {
        let anchor = ClockAnchor(utc: start, monotonicMs: 0)
        let store = try SessionStore(root: root, anchor: anchor)
        let url = try store.recordingStarted(atMonotonicMs: 500, audioTracks: [AudioTrack(index: 1, source: .mix)])
        try Data("video".utf8).write(to: url)
        try store.screenChanged(ScreenContext(app: "Safari"), atMonotonicMs: 12_000)
        let log = store.folder.appendingPathComponent(SessionStore.eventsName)
        let handle = try FileHandle(forWritingTo: log)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"type":"moment","at":"2026-12-18T19:2"#.utf8))
        try handle.close()
        return (store.folder, url.lastPathComponent)
    }

    func testFindsTheCrashedSessionOnly() throws {
        let (folder, file) = try crashedSession()
        let done = try SessionSimulator.run(root: root, startedAt: start.advanced(byMilliseconds: -3_600_000))
        let later = Date().addingTimeInterval(120)

        let open = CrashRecovery.openSessions(root: root, now: later)
        XCTAssertEqual(open.map(\.folder.lastPathComponent), [folder.lastPathComponent])
        XCTAssertEqual(open.first?.openRecordings.map(\.file), [file])
        XCTAssertEqual(open.first?.lastEventAt, start.advanced(byMilliseconds: 12_000))
        XCTAssertNil(CrashRecovery.openSession(folder: done))

        // A folder that changed in the last minute may still be recording.
        XCTAssertEqual(CrashRecovery.openSessions(root: root).count, 0)
        // The open session of this process is left alone.
        XCTAssertEqual(CrashRecovery.openSessions(root: root, excluding: [folder], now: later).count, 0)
    }

    func testCloseUsesTheMeasuredLength() throws {
        let (folder, file) = try crashedSession()
        let open = try XCTUnwrap(CrashRecovery.openSession(folder: folder))
        let m = try CrashRecovery.close(open, measured: [file: .init(file: file, durationMs: 18_000)])

        XCTAssertEqual(m.recordings.count, 1)
        XCTAssertEqual(m.recordings[0].durationMs, 18_000)
        XCTAssertEqual(m.endedAt, start.advanced(byMilliseconds: 18_500))
        XCTAssertNil(CrashRecovery.openSession(folder: folder), "closed")
        XCTAssertEqual(SessionVerifier.verify(folder: folder).errors, [])

        // The events hold it all: a later rebuild gives the same session.
        XCTAssertEqual(try SessionStore.rebuild(folder: folder), m)
        let events = try SessionStore.readEvents(folder: folder)
        XCTAssertEqual(events.suffix(2).map(\.type), [.recordingStopped, .sessionEnded])
        XCTAssertEqual(events.last?.reason, CrashRecovery.reason)
    }

    func testCloseWithNoMediaEndsAtTheLastEvent() throws {
        let (folder, file) = try crashedSession()
        let open = try XCTUnwrap(CrashRecovery.openSession(folder: folder))
        let m = try CrashRecovery.close(open, measured: [file: .init(file: file, durationMs: nil)])
        XCTAssertEqual(m.recordings[0].endedAt, start.advanced(byMilliseconds: 12_000))
        XCTAssertEqual(m.endedAt, start.advanced(byMilliseconds: 12_000))
    }

    func testAudioOnlyRepairRenamesTheRecording() throws {
        let (folder, file) = try crashedSession()
        let audio = (file as NSString).deletingPathExtension + ".m4a"
        try Data("audio".utf8).write(to: folder.appendingPathComponent(audio))
        let open = try XCTUnwrap(CrashRecovery.openSession(folder: folder))
        let m = try CrashRecovery.close(open, measured: [file: .init(file: audio, durationMs: 17_000)])
        XCTAssertEqual(m.recordings.map(\.file), [audio])
        XCTAssertEqual(try SessionStore.rebuild(folder: folder).recordings.map(\.file), [audio])
    }

    func testAppendAfterACutLineStaysReadable() throws {
        let (folder, _) = try crashedSession()
        try SessionStore.appendEvent(SessionEvent(type: .sessionEnded, at: start.advanced(byMilliseconds: 20_000)),
                                     folder: folder)
        XCTAssertEqual(try SessionStore.readEvents(folder: folder).last?.type, .sessionEnded)
    }
}
