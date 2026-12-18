import XCTest
@testable import AnnotateCore

final class SessionCombinerTests: XCTestCase {
    private var root: URL!
    private let first = UTCStamp("2026-12-18T15:00:00.000Z")!
    /// The second session starts 10 minutes after the first, for example after a crash.
    private let second = UTCStamp("2026-12-18T15:10:00.000Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-combine-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A finished session: a recording from 1 s to 61 s, one moment at 31 s
    /// with a screenshot, one transcript line at 11 s, one action item.
    private func session(at start: UTCStamp, title: String?, said: String, item: String) throws -> URL {
        let store = try SessionStore(root: root, anchor: ClockAnchor(utc: start, monotonicMs: 0), title: title)
        let url = try store.recordingStarted(atMonotonicMs: 1_000, audioTracks: AudioTrack.standard)
        try Data("video".utf8).write(to: url)
        try store.screenChanged(ScreenContext(app: "Safari"), atMonotonicMs: 5_000)
        try Data("png".utf8).write(to: store.pendingFrameURL(token: 1))
        try store.commit(MomentDraft(startedAtMs: 30_000, endedAtMs: 31_000, frameToken: 1, mode: .screen,
                                         strokes: [Stroke(id: 1, points: [InkPoint(x: 0.5, y: 0.1), InkPoint(x: 0.51, y: 0.6)])]))
        try store.finish(atMonotonicMs: 61_000)
        let line = TranscriptSegment(speaker: .me, startedAt: start.advanced(byMilliseconds: 11_000),
                                     endedAt: start.advanced(byMilliseconds: 13_000), offsetMs: 10_000, text: said)
        try SessionStore.attachTranscript([line], folder: store.folder)
        var add = WorkStore.NewItem(title: item)
        add.at = start.advanced(byMilliseconds: 31_000)
        _ = try WorkStore.add(add, to: try AgentSession(folder: store.folder), now: start.advanced(byMilliseconds: 70_000))
        return store.folder
    }

    private func combine(_ folders: [URL], lengths: [Int64]) throws -> (URL, SessionCombiner.Result) {
        let plan = try SessionCombiner.plan(folders)
        let work = root.appendingPathComponent(".combining-test", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        if let file = plan.recordingFile { try Data("joined".utf8).write(to: work.appendingPathComponent(file)) }
        let joined = SessionCombiner.Joined(partDurationsMs: lengths, widthPx: 1920, heightPx: 1080, codec: "hevc",
                                            audioTracks: AudioTrack.standard)
        let result = try SessionCombiner.write(plan, joined: joined, to: work)
        // The app puts the sources away, then gives the folder its name.
        for s in plan.sources { try FileManager.default.removeItem(at: s.folder) }
        let target = root.appendingPathComponent(plan.folderName, isDirectory: true)
        try FileManager.default.moveItem(at: work, to: target)
        _ = try SessionCombiner.settle(folder: target)
        return (target, result)
    }

    func testCombinedSessionPlaysWithNoGap() throws {
        let b = try session(at: second, title: nil, said: "second part", item: "Follow up B")
        let a = try session(at: first, title: "Weekly sync", said: "first part", item: "Follow up A")
        let (folder, result) = try combine([b, a], lengths: [60_000, 60_000])
        XCTAssertFalse(result.needsTranscript)

        let m = try SessionStore.load(folder: folder)
        XCTAssertEqual(m.id, folder.lastPathComponent)
        XCTAssertEqual(m.id, SessionManifest.folderName(startedAt: first, title: "Weekly sync"))
        XCTAssertEqual(m.title, "Weekly sync")
        XCTAssertEqual(m.startedAt, first)
        XCTAssertEqual(m.endedAt, second.advanced(byMilliseconds: 61_000))
        XCTAssertEqual(m.combinedFrom?.map(\.startedAt), [first, second])

        // One recording, two parts, no gap.
        XCTAssertEqual(m.recordings.count, 1)
        let r = m.recordings[0]
        XCTAssertEqual(r.parts?.map(\.offsetMs), [0, 60_000])
        XCTAssertEqual(r.durationMs, 120_000)
        XCTAssertEqual(r.file, Recording.fileName(startedAt: first.advanced(byMilliseconds: 1_000)))

        // Moments keep their UTC time; the second moves by the first part.
        XCTAssertEqual(m.moments.map(\.endedAt), [first.advanced(byMilliseconds: 31_000), second.advanced(byMilliseconds: 31_000)])
        XCTAssertEqual(m.moments.map(\.videoOffsetMs), [30_000, 90_000])
        XCTAssertEqual(Set(m.moments.compactMap(\.recording)), [r.file])
        for moment in m.moments {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(moment.screenshot ?? "-").path))
        }
        XCTAssertEqual(m.screens?.count, 2)

        // Transcript lines move the same way, and land near their moments.
        let lines = try SessionStore.loadTranscript(folder: folder)
        XCTAssertEqual(lines.map(\.text), ["first part", "second part"])
        XCTAssertEqual(lines.map(\.offsetMs), [10_000, 70_000])
        XCTAssertEqual(m.moments[1].saidAround?.map(\.text), ["second part"])

        // The review timeline is one stretch of 120 s.
        let review = SessionReview(folder: folder, manifest: m, transcript: lines)
        XCTAssertEqual(review.durationMs, 120_000)
        XCTAssertEqual(review.markers.map(\.positionMs), [30_000, 90_000])
        XCTAssertEqual(review.lineIndex(atMs: 75_000), 1)

        // Action items get new numbers and the joined position.
        let work = try AnnotateJSON.decoder().decode(SessionWork.self, from: Data(contentsOf: WorkStore.url(folder)))
        XCTAssertEqual(work.session, m.id)
        XCTAssertEqual(work.items.map(\.id), ["A1", "A2"])
        XCTAssertEqual(work.items.map(\.title), ["Follow up A", "Follow up B"])
        XCTAssertEqual(work.items.map(\.videoOffsetMs), [30_000, 90_000])

        XCTAssertEqual(SessionVerifier.verify(folder: folder).errors, [])
        // The events hold it all: a rebuild gives the same session.
        XCTAssertEqual(try SessionStore.rebuild(folder: folder), m)
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent(SessionStore.markdownName), encoding: .utf8)
            .contains("Combined from 2 sessions"))
    }

    func testTimeBetweenPartsGoesToTheNextPart() {
        let parts = [RecordingPart(session: "a", file: "a.mp4", startedAt: first, offsetMs: 0, durationMs: 60_000),
                     RecordingPart(session: "b", file: "b.mp4", startedAt: second, offsetMs: 60_000, durationMs: 30_000)]
        let r = Recording(file: "joined.mp4", startedAt: first, endedAt: parts[1].endedAt, parts: parts)
        XCTAssertEqual(r.durationMs, 90_000)
        XCTAssertEqual(r.offsetMs(at: first.advanced(byMilliseconds: 20_000)), 20_000)
        XCTAssertEqual(r.offsetMs(at: first.advanced(byMilliseconds: 300_000)), 60_000, "in the gap")
        XCTAssertEqual(r.offsetMs(at: second.advanced(byMilliseconds: 5_000)), 65_000)
        XCTAssertEqual(r.stamp(atOffsetMs: 65_000), second.advanced(byMilliseconds: 5_000))
        XCTAssertEqual(r.stamp(atOffsetMs: 20_000), first.advanced(byMilliseconds: 20_000))
        // A recording in one piece is as before.
        let plain = Recording(file: "x.mp4", startedAt: first, endedAt: first.advanced(byMilliseconds: 10_000))
        XCTAssertEqual(plain.offsetMs(at: first.advanced(byMilliseconds: 4_000)), 4_000)
        XCTAssertEqual(plain.durationMs, 10_000)
    }

    func testAReaderOfAnOlderManifestIgnoresParts() throws {
        let parts = [RecordingPart(session: "a", file: "a.mp4", startedAt: first, offsetMs: 0, durationMs: 1_000)]
        let data = try AnnotateJSON.encoder().encode(Recording(file: "j.mp4", startedAt: first, parts: parts))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"parts\""))
        XCTAssertTrue(text.contains("\"offset_ms\""))
        XCTAssertEqual(try AnnotateJSON.decoder().decode(Recording.self, from: data).parts, parts)
    }

    func testCombiningACombinedSessionKeepsEveryPart() throws {
        let a = try session(at: first, title: "Weekly sync", said: "one", item: "One")
        let b = try session(at: second, title: nil, said: "two", item: "Two")
        let (ab, _) = try combine([a, b], lengths: [60_000, 60_000])
        let c = try session(at: second.advanced(byMilliseconds: 600_000), title: nil, said: "three", item: "Three")
        let (abc, _) = try combine([ab, c], lengths: [120_000, 60_000])
        let m = try SessionStore.load(folder: abc)
        XCTAssertEqual(m.recordings[0].parts?.map(\.offsetMs), [0, 60_000, 120_000])
        XCTAssertEqual(m.combinedFrom?.count, 3)
        XCTAssertEqual(m.moments.map(\.videoOffsetMs), [30_000, 90_000, 150_000])
        XCTAssertEqual(try SessionStore.loadTranscript(folder: abc).map(\.offsetMs), [10_000, 70_000, 130_000])
        XCTAssertEqual(SessionVerifier.verify(folder: abc).errors, [])
    }

    func testASourceWithNoTranscriptAsksForANewOne() throws {
        let a = try session(at: first, title: nil, said: "one", item: "One")
        let b = try session(at: second, title: nil, said: "two", item: "Two")
        try FileManager.default.removeItem(at: b.appendingPathComponent(SessionStore.transcriptName))
        let (folder, result) = try combine([a, b], lengths: [60_000, 60_000])
        XCTAssertTrue(result.needsTranscript)
        XCTAssertEqual(try SessionStore.loadTranscript(folder: folder), [])
    }

    func testRefusesWhatCannotBeCombined() throws {
        let a = try session(at: first, title: nil, said: "one", item: "One")
        XCTAssertThrowsError(try SessionCombiner.plan([a])) { XCTAssertEqual($0 as? SessionCombiner.Failure, .tooFew) }
        XCTAssertThrowsError(try SessionCombiner.plan([a, a])) {
            XCTAssertEqual($0 as? SessionCombiner.Failure, .sameSession(a.lastPathComponent))
        }

        // A session that is still open.
        let open = try SessionStore(root: root, anchor: ClockAnchor(utc: second, monotonicMs: 0))
        XCTAssertThrowsError(try SessionCombiner.plan([a, open.folder])) {
            XCTAssertEqual($0 as? SessionCombiner.Failure, .notFinished(open.folder.lastPathComponent))
        }

        // A recording that lives only in Drive.
        let b = try session(at: second.advanced(byMilliseconds: 600_000), title: nil, said: "two", item: "Two")
        let file = try SessionStore.load(folder: b).recordings[0].file
        try FileManager.default.removeItem(at: b.appendingPathComponent(file))
        XCTAssertThrowsError(try SessionCombiner.plan([a, b])) {
            XCTAssertEqual($0 as? SessionCombiner.Failure, .recordingNotHere(session: b.lastPathComponent, file: file))
        }
    }

    // MARK: After a crash

    /// A session that recovery closed after a crash, from `start` to 61 s.
    private func crashed(at start: UTCStamp) throws -> URL {
        let store = try SessionStore(root: root, anchor: ClockAnchor(utc: start, monotonicMs: 0), title: "Crashed")
        let url = try store.recordingStarted(atMonotonicMs: 1_000, audioTracks: AudioTrack.standard)
        try Data("video".utf8).write(to: url)
        let open = try XCTUnwrap(CrashRecovery.openSession(folder: store.folder))
        try CrashRecovery.close(open, measured: [url.lastPathComponent: .init(file: url.lastPathComponent, durationMs: 60_000)])
        return store.folder
    }

    func testTheSessionAfterACrashFindsIt() throws {
        let gone = try crashed(at: first)
        let next = try session(at: second, title: nil, said: "two", item: "Two")
        XCTAssertEqual(SessionCombiner.crashedBefore(next)?.lastPathComponent, gone.lastPathComponent)
        XCTAssertNil(SessionCombiner.crashedBefore(gone))
        XCTAssertEqual(SessionCombiner.crashPair(gone).map { [$0.crashed, $0.after].map(\.lastPathComponent) },
                       [gone, next].map(\.lastPathComponent))
        XCTAssertEqual(SessionCombiner.crashPair(next)?.crashed.lastPathComponent, gone.lastPathComponent)

        // A session that ended normally, or a crash long ago, gives no offer.
        let later = try session(at: second.advanced(byMilliseconds: 600_000), title: "Later", said: "three", item: "Three")
        XCTAssertNil(SessionCombiner.crashedBefore(later))
        // A crash, then a new recording 20 min later: not a re-open of the same meeting.
        let gone2 = try crashed(at: first.advanced(byMilliseconds: 3_600_000))
        let tooLate = try session(at: first.advanced(byMilliseconds: 3_600_000 + 61_000 + 20 * 60_000),
                                  title: "Next", said: "x", item: "X")
        XCTAssertNil(SessionCombiner.crashedBefore(tooLate), "\(gone2.lastPathComponent) ended 20 min before")
    }

    func testAnOpenSessionCountsAsCrashed() throws {
        let open = try SessionStore(root: root, anchor: ClockAnchor(utc: first, monotonicMs: 0), title: "Open")
        try open.screenChanged(ScreenContext(app: "Safari"), atMonotonicMs: 5_000)
        let next = try session(at: second, title: nil, said: "two", item: "Two")
        XCTAssertEqual(SessionCombiner.crashedBefore(next)?.lastPathComponent, open.folder.lastPathComponent)
    }

    func testTheNoticesNudgeAfterACrash() {
        let start = Notices.recordingStarted(title: "Sync", session: "s", afterCrash: true)
        XCTAssertEqual(start.line, "Recording · Sync. The last session crashed: you can combine the two when you stop.")
        XCTAssertEqual(start.actions, [.learnMore])
        let stop = Notices.recordingEnded(durationMs: 120_000, moments: 1, session: "s", afterCrash: true)
        XCTAssertEqual(stop.line, "Saved · 2 min, 1 moment. Combine with the session that crashed?")
        XCTAssertEqual(stop.actions, [.combine, .open])
        let back = Notices.recovered(durationMs: 720_000, moments: 2, session: "s")
        XCTAssertEqual(back.line, "Recovered after a crash · 12 min, 2 moments saved")
        XCTAssertEqual(back.actions, [.open, .learnMore])
        // Without a crash the words are as before.
        XCTAssertEqual(Notices.recordingEnded(durationMs: 120_000, moments: 0, session: "s").actions, [.open, .showInFinder])
    }
}
