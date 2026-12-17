import XCTest
@testable import AnnotateCore

final class SessionTests: XCTestCase {
    private var root: URL!
    private let start = UTCStamp("2026-12-17T04:48:59.120Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func exists(_ folder: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    func testMeetingAudioTrackRoundTrips() throws {
        let track = AudioTrack(index: 4, source: .meeting)
        let data = try AnnotateJSON.encoder(pretty: false).encode(track)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"index":4,"source":"meeting","speaker":"others"}"#)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(AudioTrack.self, from: data), track)
    }

    func testFolderName() {
        XCTAssertEqual(SessionManifest.folderName(startedAt: start, title: "Weekly sync!"), "2026-12-17T04-48-59Z weekly-sync")
        XCTAssertEqual(SessionManifest.folderName(startedAt: start, title: nil), "2026-12-17T04-48-59Z")
        XCTAssertEqual(SessionManifest.folderName(startedAt: start, title: " /:* "), "2026-12-17T04-48-59Z")
    }

    func testSimulatedSessionKeepsTheContract() throws {
        let folder = try SessionSimulator.run(root: root, startedAt: start, title: "Weekly sync")
        XCTAssertEqual(folder.lastPathComponent, "2026-12-17T04-48-59Z weekly-sync")

        let report = SessionVerifier.verify(folder: folder)
        XCTAssertEqual(report.issues, [])

        let m = try SessionStore.load(folder: folder)
        XCTAssertEqual(m.recordings.map(\.file), ["recording_2026-12-17T04-49-00.120Z.mp4"])
        XCTAssertEqual(m.moments.map(\.id), ["2026-12-17T04-49-06.720Z", "2026-12-17T04-49-25.120Z"])
        XCTAssertEqual(m.moments.map(\.strokes.count), [3, 1])
        XCTAssertEqual(m.endedAt?.rfc3339, "2026-12-17T04:50:30.120Z")

        // Correlation is subtraction: screenshot UTC minus recording UTC is the video offset.
        for moment in m.moments {
            let shot = UTCStamp(String(moment.screenshot!.dropFirst("moments/".count).dropLast(".png".count)))!
            XCTAssertEqual(shot.milliseconds(since: m.recordings[0].startedAt), moment.videoOffsetMs)
        }
        XCTAssertEqual(m.moments.map(\.videoOffsetMs), [6_600, 25_000])

        for name in ["session.json", "SESSION.md", "events.jsonl", "transcript.json", "transcript.md",
                     "moments/2026-12-17T04-49-06.720Z.png", "moments/2026-12-17T04-49-06.720Z.json"] {
            XCTAssertTrue(exists(folder, name), name)
        }
        XCTAssertFalse(exists(folder, "moments/.pending"), "unused frames are removed")
    }

    func testTranscriptLinksToMomentsAndDropsEcho() throws {
        let folder = try SessionSimulator.run(root: root, startedAt: start)
        let m = try SessionStore.load(folder: folder)
        let transcript = try SessionStore.loadTranscript(folder: folder)
        XCTAssertEqual(transcript.count, 4, "the echo line is dropped")
        XCTAssertFalse(transcript.contains { $0.speaker == .me && $0.text.hasPrefix("and which") })
        XCTAssertEqual(m.moments[0].saidAround?.map(\.speaker), [.others, .me])
        XCTAssertEqual(m.moments[1].saidAround?.last?.text, "This row. Hosting costs doubled since October.")

        let md = try String(contentsOf: folder.appendingPathComponent("SESSION.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("### 1. 04:49:06Z · video 00:00:06"))
        XCTAssertTrue(md.contains("- Video offset: 00:00:06.600 (6600 ms)"))
        XCTAssertTrue(md.contains("- Ink: 3 strokes in the top right (x 58-83%, y 22-40%)"))
        XCTAssertTrue(md.contains("  - [04:49:03Z] me: Yes. This number in the top right is the one that worries me."))
        XCTAssertTrue(md.contains("[04:49:01Z +00:00:01] others: Can you show where the forecast changed?"))
    }

    func testRebuildAfterACrash() throws {
        let folder = try SessionSimulator.run(root: root, startedAt: start)
        let before = try SessionStore.load(folder: folder)

        // A crash: no manifest, no summary, and a cut last line in the log.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("session.json"))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("SESSION.md"))
        let log = folder.appendingPathComponent("events.jsonl")
        var lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.removeLast().contains("session_ended"))
        lines.append("{\"type\":\"moment\",\"at\":\"2026-12-17T04:5")
        try lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)

        let rebuilt = try SessionStore.rebuild(folder: folder)
        XCTAssertEqual(rebuilt.moments, before.moments)
        XCTAssertEqual(rebuilt.recordings, before.recordings)
        XCTAssertEqual(rebuilt.transcript, "transcript.json")
        XCTAssertEqual(SessionVerifier.verify(folder: folder).errors, [])
    }

    func testMomentWithoutARecordingHasNoOffset() throws {
        let anchor = ClockAnchor(utc: start, monotonicMs: 0)
        let store = try SessionStore(root: root, anchor: anchor)
        var driver = SessionDriver(store: store) { _ in nil }
        try driver.apply(driver.engine.setPen(armed: true, at: 0))
        try driver.apply(driver.engine.strokeBegan(at: 100))
        try driver.apply(driver.engine.strokeEnded(points: [InkPoint(x: 0.5, y: 0.5)], at: 200))
        try driver.advance(to: 10_000)
        try store.finish(atMonotonicMs: 10_000)

        let m = try SessionStore.load(folder: store.folder)
        XCTAssertEqual(m.moments.count, 1)
        XCTAssertNil(m.moments[0].videoOffsetMs)
        XCTAssertNil(m.moments[0].recording)
        XCTAssertNil(m.moments[0].screenshot)
        let report = SessionVerifier.verify(folder: store.folder)
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(report.issues.map(\.message), ["moment 2026-12-17T04-48-59.320Z: no screenshot"])
    }

    func testVerifierFindsBrokenSessions() throws {
        let folder = try SessionSimulator.run(root: root, startedAt: start)
        var m = try SessionStore.load(folder: folder)
        m.moments[0].videoOffsetMs = 6_601
        m.moments[1].screenshot = "moments/wrong.png"
        try AnnotateJSON.encoder().encode(m).write(to: folder.appendingPathComponent("session.json"))
        try FileManager.default.removeItem(at: folder.appendingPathComponent(m.recordings[0].file))

        let errors = SessionVerifier.verify(folder: folder).errors.map(\.message)
        XCTAssertEqual(errors.count, 4)
        XCTAssertTrue(errors.contains { $0.contains("the file is missing") })
        XCTAssertTrue(errors.contains { $0.contains("video_offset_ms is 6601, but ended_at minus the recording start is 6600") })
        XCTAssertTrue(errors.contains { $0.contains("does not match the id") })
        XCTAssertTrue(errors.contains { $0.contains("moments/wrong.png is missing") })
    }

    func testManifestJSONUsesSnakeCaseAndUTC() throws {
        let folder = try SessionSimulator.run(root: root, startedAt: start)
        let json = try String(contentsOf: folder.appendingPathComponent("session.json"), encoding: .utf8)
        for key in ["\"schema_version\" : 1", "\"video_offset_ms\" : 6600", "\"started_at\" : \"2026-12-17T04:48:59.120Z\"",
                    "\"said_around\"", "\"audio_tracks\"", "\"expiry_ms\" : 60000"] {
            XCTAssertTrue(json.contains(key), key)
        }
    }

    func testRecordingHasAMixTrackFirst() throws {
        let folder = try SessionSimulator.run(root: root, startedAt: start)
        let recording = try SessionStore.load(folder: folder).recordings[0]
        XCTAssertEqual(recording.audioTracks.map(\.source), [.mix, .system, .microphone])
        XCTAssertEqual(recording.audioTracks.map(\.speaker), [nil, .others, .me])
        XCTAssertEqual(recording.audioTrack(.microphone)?.index, 3)
        // A two-track file from an early build still decodes.
        let old = #"{"index": 1, "source": "system", "speaker": "others"}"#
        XCTAssertEqual(try AnnotateJSON.decoder().decode(AudioTrack.self, from: Data(old.utf8)).speaker, .others)
    }

    func testEchoNeedsOverlapAndSimilarity() {
        func seg(_ s: Speaker, _ from: Int64, _ text: String) -> TranscriptSegment {
            TranscriptSegment(speaker: s, startedAt: start.advanced(byMilliseconds: from),
                              endedAt: start.advanced(byMilliseconds: from + 2_000), offsetMs: from, text: text)
        }
        let system = [seg(.others, 10_000, "Which line item drives that change?")]
        let merged = TranscriptMerger.merge(microphone: [
            seg(.me, 10_300, "which line item drives that change"),   // echo: dropped
            seg(.me, 60_000, "which line item drives that change"),   // same words much later: kept
            seg(.me, 10_500, "I think it is hosting"),                // different words: kept
            seg(.me, 10_100, "that change"),                          // too short to judge: kept
        ], system: system)
        XCTAssertEqual(merged.filter { $0.speaker == .me }.count, 3)
        XCTAssertEqual(merged.map(\.startedAt), merged.map(\.startedAt).sorted())
    }

    func testEchoThatSpansTwoSystemLinesIsDropped() {
        func seg(_ s: Speaker, _ from: Int64, _ to: Int64, _ text: String) -> TranscriptSegment {
            TranscriptSegment(speaker: s, startedAt: start.advanced(byMilliseconds: from),
                              endedAt: start.advanced(byMilliseconds: to), offsetMs: from, text: text)
        }
        let system = [seg(.others, 5_000, 7_000, "Second sentence of the test."),
                      seg(.others, 7_200, 9_000, "It has more words.")]
        let merged = TranscriptMerger.merge(microphone: [
            seg(.me, 5_300, 9_100, "sentence of the test it has more words"),
        ], system: system)
        XCTAssertEqual(merged.map(\.speaker), [.others, .others])
    }

    func testARecordingWithAnUnknownAudioSourceStillLoads() throws {
        let json = """
        {"file":"recording_2026-12-17T04-49-00.120Z.mp4","started_at":"2026-12-17T04:49:00.120Z",
         "audio_tracks":[{"index":1,"source":"mix"},{"index":2,"source":"system","speaker":"others"},
                         {"index":3,"source":"microphone","speaker":"me"},
                         {"index":4,"source":"a_future_source","speaker":"others"}]}
        """
        let recording = try AnnotateJSON.decoder().decode(Recording.self, from: Data(json.utf8))
        XCTAssertEqual(recording.audioTracks.map(\.source), [.mix, .system, .microphone])
        XCTAssertEqual(recording.audioTrack(.microphone)?.index, 3)
    }

    func testAFinishedSessionHasAReviewPageAndTheTranscriptUpdatesIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try SessionSimulator.run(root: root, startedAt: UTCStamp("2026-12-17T04:48:59.120Z")!)
        let page = folder.appendingPathComponent("review.html")
        let data = folder.appendingPathComponent("review-data.js")
        XCTAssertTrue(FileManager.default.fileExists(atPath: page.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: data.path))

        let line = TranscriptSegment(speaker: .me, startedAt: UTCStamp("2026-12-17T04:49:05.000Z")!,
                                     endedAt: UTCStamp("2026-12-17T04:49:07.000Z")!, offsetMs: 4880,
                                     text: "A line that only this test says.")
        try SessionStore.attachTranscript([line], folder: folder)
        let script = try String(contentsOf: data, encoding: .utf8)
        XCTAssertTrue(script.contains("A line that only this test says."))
    }
}
