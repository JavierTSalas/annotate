@testable import AnnotateCore
@testable import AnnotateSpeech
import Foundation
import XCTest

// Tests of the mapping from recognizer output to the session transcript.
// They use fakes, so they need no speech model, no microphone and no media.

let recordingStart = UTCStamp("2026-12-17T04:49:00.120Z")!

func words(_ pairs: [(String, Double, Double)]) -> [RecognizedToken] {
    pairs.map { RecognizedToken(text: $0.0, start: $0.1, end: $0.2) }
}

final class SegmentBuilderTests: XCTestCase {
    func testCutsAtSentenceEnd() {
        let phrase = RecognizedPhrase(text: "Can you show it? Yes.", start: 1, end: 3, tokens: words([
            ("Can", 1.0, 1.2), (" you", 1.2, 1.4), (" show", 1.4, 1.7), (" it?", 1.7, 2.0), (" Yes.", 2.4, 3.0),
        ]))
        let lines = SegmentBuilder().segments(from: [phrase], speaker: .others, recordingStartedAt: recordingStart)
        XCTAssertEqual(lines.map(\.text), ["Can you show it?", "Yes."])
        XCTAssertEqual(lines.map(\.offsetMs), [1_000, 2_400])
        XCTAssertEqual(lines[0].endedAt, UTCStamp("2026-12-17T04:49:02.120Z"))
    }

    func testCutsAtPause() {
        let phrase = RecognizedPhrase(text: "one two three", start: 0, end: 5, tokens: words([
            ("one", 0, 0.4), (" two", 0.5, 0.9), (" three", 3.0, 3.5),
        ]))
        let lines = SegmentBuilder().segments(from: [phrase], speaker: .me, recordingStartedAt: recordingStart)
        XCTAssertEqual(lines.map(\.text), ["one two", "three"])
        XCTAssertEqual(lines.map(\.speaker), [.me, .me])
    }

    func testCutsAtMaximumLength() {
        let tokens = (0..<30).map { RecognizedToken(text: " w\($0)", start: Double($0), end: Double($0) + 0.9) }
        let phrase = RecognizedPhrase(text: "", start: 0, end: 30, tokens: tokens)
        let lines = SegmentBuilder(maxLineSeconds: 10).segments(from: [phrase], speaker: .others,
                                                                recordingStartedAt: recordingStart)
        XCTAssertEqual(lines.count, 3)
        for line in lines {
            XCTAssertLessThanOrEqual(line.endedAt.milliseconds(since: line.startedAt), 10_000)
        }
        XCTAssertEqual(lines.map(\.text).joined(separator: " ").split(separator: " ").count, 30, "No word is lost")
    }

    func testPhraseWithoutTokensIsOneLine() {
        let phrase = RecognizedPhrase(text: "  Hello   there  ", start: 2.5, end: 3.25)
        let lines = SegmentBuilder().segments(from: [phrase], speaker: .others, recordingStartedAt: recordingStart)
        XCTAssertEqual(lines.map(\.text), ["Hello there"])
        XCTAssertEqual(lines[0].offsetMs, 2_500)
        XCTAssertEqual(lines[0].endedAt.milliseconds(since: recordingStart), 3_250)
    }

    func testTrackOffsetMovesEveryLine() {
        let phrase = RecognizedPhrase(text: "Later.", start: 0.5, end: 1)
        let lines = SegmentBuilder().segments(from: [phrase], speaker: .me, recordingStartedAt: recordingStart,
                                              trackOffsetMs: 1_000)
        XCTAssertEqual(lines[0].offsetMs, 1_500)
        XCTAssertEqual(lines[0].startedAt, UTCStamp("2026-12-17T04:49:01.620Z"))
    }

    /// A result without word times starts where the result before it ended.
    /// The level envelope moves the line to where speech really starts.
    func testEnvelopeMovesLineToTheSpeech() {
        // 20 ms frames: silence to 1.7 s, speech 1.7 s to 3.0 s, silence after.
        var envelope = [Float](repeating: 0.001, count: 250)
        for i in 85..<150 { envelope[i] = 0.2 }
        let phrase = RecognizedPhrase(text: "Second sentence.", start: 0.4, end: 4.0)
        let lines = SegmentBuilder().segments(from: [phrase], speaker: .others, recordingStartedAt: recordingStart,
                                              envelope: envelope, envelopeFrameMs: 20)
        XCTAssertEqual(Double(lines[0].offsetMs), 1_680, accuracy: 20)
        XCTAssertEqual(Double(lines[0].endedAt.milliseconds(since: recordingStart)), 3_020, accuracy: 20)
    }

    /// The Mac case: the first word's range starts where the result before
    /// ended, at 12.96 s, and holds the tail of the sentence before it.
    /// The word itself starts at 17.1 s.
    func testFirstWordRangeWithTheTailOfTheSentenceBefore() {
        var envelope = [Float](repeating: 0.001, count: 1_000)   // 20 s
        for i in 648..<700 { envelope[i] = 0.2 }   // 12.96 to 14.0 s: the tail before
        for i in 855..<900 { envelope[i] = 0.25 }  // 17.1 to 18.0 s: this line
        let phrase = RecognizedPhrase(text: "Third sentence.", start: 12.96, end: 18.06, tokens: words([
            ("Third", 12.96, 17.5), (" sentence.", 17.5, 18.0),
        ]))
        let lines = SegmentBuilder().segments(from: [phrase], speaker: .others, recordingStartedAt: recordingStart,
                                              envelope: envelope)
        XCTAssertEqual(Double(lines[0].offsetMs), 17_080, accuracy: 30)
        XCTAssertEqual(Double(lines[0].endedAt.milliseconds(since: recordingStart)), 18_000, accuracy: 30)
    }

    func testAPauseInsideTheLineDoesNotMoveTheStart() {
        // Sound 1.0 to 2.0 s, a 0.5 s pause, sound 2.5 to 4.0 s. The first
        // word ends at 1.4 s, so the pause after it is not an onset.
        var envelope = [Float](repeating: 0, count: 250)
        for i in 50..<100 { envelope[i] = 0.2 }
        for i in 125..<200 { envelope[i] = 0.2 }
        let phrase = RecognizedPhrase(text: "One two three.", start: 1.0, end: 4.0, tokens: words([
            ("One", 1.0, 1.4), (" two", 1.4, 2.0), (" three.", 2.5, 4.0),
        ]))
        let lines = SegmentBuilder().segments(from: [phrase], speaker: .me, recordingStartedAt: recordingStart,
                                              envelope: envelope)
        XCTAssertEqual(lines[0].offsetMs, 1_000)
    }

    func testEnvelopeNeverMakesALineLongerOrMovesASilentLine() {
        let loud = [Float](repeating: 0.3, count: 100)
        let phrase = RecognizedPhrase(text: "All sound.", start: 0.5, end: 1.0)
        let lines = SegmentBuilder().segments(from: [phrase], speaker: .me, recordingStartedAt: recordingStart,
                                              envelope: loud)
        XCTAssertEqual(lines[0].offsetMs, 500)
        XCTAssertEqual(lines[0].endedAt.milliseconds(since: recordingStart), 1_000)
        let quiet = [Float](repeating: 0, count: 100)
        let still = SegmentBuilder().segments(from: [phrase], speaker: .me, recordingStartedAt: recordingStart,
                                              envelope: quiet)
        XCTAssertEqual(still[0].offsetMs, 500)
    }

    func testDropsEmptyAndPunctuationOnlyLines() {
        let phrases = [RecognizedPhrase(text: " ", start: 0, end: 1), RecognizedPhrase(text: "...", start: 1, end: 2)]
        XCTAssertTrue(SegmentBuilder().segments(from: phrases, speaker: .me, recordingStartedAt: recordingStart).isEmpty)
    }

    func testSortsPhrasesAndKeepsEndAfterStart() {
        let phrases = [RecognizedPhrase(text: "Second.", start: 5, end: 6),
                       RecognizedPhrase(text: "First.", start: 1, end: 0.5)]
        let lines = SegmentBuilder().segments(from: phrases, speaker: .others, recordingStartedAt: recordingStart)
        XCTAssertEqual(lines.map(\.text), ["First.", "Second."])
        XCTAssertGreaterThanOrEqual(lines[0].endedAt, lines[0].startedAt)
    }
}

final class SpeechRegionsTests: XCTestCase {
    func testFindsOneShortSentenceAfterLongSilence() {
        // 20 ms frames: zeros for 290 s, then 5 s of sound, then 1 s of zeros.
        var envelope = [Float](repeating: 0, count: 14_800)
        for i in 14_500..<14_750 { envelope[i] = 0.2 }
        let regions = SpeechRegions.find(envelope: envelope, frameMs: 20)
        XCTAssertEqual(regions.count, 1)
        XCTAssertEqual(regions[0].lowerBound, 289.5, accuracy: 0.001)
        XCTAssertEqual(regions[0].upperBound, 295.5, accuracy: 0.001)
        XCTAssertTrue(SpeechRegions.worthSplitting(regions, durationSeconds: 296))
    }

    func testShortPausesStayInOneRegion() {
        var envelope = [Float](repeating: 0.1, count: 1_000)
        for i in 300..<500 { envelope[i] = 0 }   // 4 s pause
        let regions = SpeechRegions.find(envelope: envelope, frameMs: 20)
        XCTAssertEqual(regions.count, 1)
        XCTAssertFalse(SpeechRegions.worthSplitting(regions, durationSeconds: 20))
    }

    func testLongGapSplitsAndShiftMovesTimes() {
        var envelope = [Float](repeating: 0, count: 3_000)   // 60 s
        for i in 0..<100 { envelope[i] = 0.1 }               // 0 to 2 s
        for i in 2_500..<2_600 { envelope[i] = 0.1 }         // 50 to 52 s
        let regions = SpeechRegions.find(envelope: envelope, frameMs: 20)
        XCTAssertEqual(regions.count, 2)
        XCTAssertEqual(regions[1].lowerBound, 49.5, accuracy: 0.001)
        let moved = SpeechRegions.shift([RecognizedPhrase(text: "Hi.", start: 1, end: 2,
                                                          tokens: words([("Hi.", 1, 2)]))], by: 49.5)
        XCTAssertEqual(moved[0].start, 50.5)
        XCTAssertEqual(moved[0].tokens[0].end, 51.5)
    }
}

final class TrackPlanTests: XCTestCase {
    func testDefaultLayoutWhenNoTrackList() {
        let plan = TrackPlan.tracks(for: Recording(file: "r.mp4", startedAt: recordingStart))
        XCTAssertEqual(plan.map(\.index), [1, 2])
        XCTAssertEqual(plan.map(TrackPlan.speaker), [.others, .me])
    }

    func testChoosesBySourceNotByIndex() {
        let recording = Recording(file: "r.mp4", startedAt: recordingStart, audioTracks: [
            AudioTrack(index: 3, source: .microphone, speaker: .me),
            AudioTrack(index: 2, source: .system, speaker: .others),
        ])
        let plan = TrackPlan.tracks(for: recording)
        XCTAssertEqual(plan.map(\.index), [2, 3])
        XCTAssertEqual(plan.map(TrackPlan.speaker), [.others, .me])
    }

    func testStandardLayoutSkipsTheMix() {
        let plan = TrackPlan.tracks(for: Recording(file: "r.mp4", startedAt: recordingStart,
                                                   audioTracks: AudioTrack.standard))
        XCTAssertEqual(plan.map(\.source), [.system, .microphone])
        XCTAssertEqual(plan.map(\.index), [2, 3])
        XCTAssertEqual(plan.map(TrackPlan.speaker), [.others, .me])
    }

    func testMeetingTrackComesBeforeSystem() {
        let recording = Recording(file: "r.mp4", startedAt: recordingStart,
                                  audioTracks: AudioTrack.standard + [AudioTrack(index: 4, source: .meeting)])
        let choices = TrackPlan.choices(for: recording)
        XCTAssertEqual(choices.map(\.speaker), [.others, .me])
        XCTAssertEqual(choices[0].tracks.map(\.source), [.meeting, .system])
        XCTAssertEqual(TrackPlan.tracks(for: recording).map(\.index), [3, 4])
    }

    func testMicrophoneIsAlwaysMe() {
        let mislabeled = AudioTrack(index: 1, source: .microphone, speaker: .others)
        XCTAssertEqual(TrackPlan.speaker(for: mislabeled), .me)
    }
}

// MARK: Fakes

/// Writes an empty file and reports the offset, duration and peak that the
/// test set for each track.
struct FakeExtractor: AudioExtracting {
    var tracks: [Int: ExtractedAudio]
    /// Audio for whole files, by file name. Checked before `tracks`.
    var files: [String: ExtractedAudio] = [:]

    func extract(from media: URL, audioTrackIndex: Int, to output: URL) async throws -> ExtractedAudio {
        guard var audio = files[media.lastPathComponent] ?? tracks[audioTrackIndex] else {
            throw TranscriptionError.trackNotFound(file: media.lastPathComponent, index: audioTrackIndex)
        }
        _ = FileManager.default.createFile(atPath: output.path, contents: Data())
        audio.url = output
        return audio
    }

    func slice(_ audio: URL, from start: Double, to end: Double, output: URL) throws -> URL {
        _ = FileManager.default.createFile(atPath: output.path, contents: Data("\(start)".utf8))
        return output
    }
}

/// Returns the phrases that the test set for each extracted file name.
struct FakeRecognizer: SpeechRecognizing {
    var byFile: [String: [RecognizedPhrase]]
    var calls = CallLog()

    func recognize(audioFile: URL, locale: String?, progress: ProgressHandler?) async throws -> [RecognizedPhrase] {
        calls.add(audioFile.lastPathComponent)
        progress?(.transcribing(fraction: 1))
        return byFile[audioFile.lastPathComponent] ?? []
    }
}

final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

func audio(offsetMs: Int64 = 0, durationMs: Int64 = 4_000, peak: Float = 0.5) -> ExtractedAudio {
    ExtractedAudio(url: URL(fileURLWithPath: "/dev/null"), startOffsetMs: offsetMs, durationMs: durationMs, peak: peak)
}

final class OnDeviceTranscriberTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A finished session with one recording and one moment at 04:49:06.720Z.
    func makeSession(tracks: [AudioTrack]) throws -> URL {
        let anchor = ClockAnchor(utc: UTCStamp("2026-12-17T04:48:59.120Z")!, monotonicMs: 10_000)
        let store = try SessionStore(root: root, anchor: anchor, title: "Transcribe me")
        let file = try store.recordingStarted(atMonotonicMs: 11_000, audioTracks: tracks)
        _ = FileManager.default.createFile(atPath: file.path, contents: Data("media".utf8))
        let stroke = Stroke(id: 1, points: [InkPoint(x: 0.1, y: 0.1), InkPoint(x: 0.2, y: 0.2, t: 100)])
        try store.commit(MomentDraft(startedAtMs: 17_000, endedAtMs: 17_600, frameToken: 1, mode: .screen,
                                     strokes: [stroke]))
        try store.finish(atMonotonicMs: 20_000)
        return store.folder
    }

    func testTranscribesASessionMergesAndPassesVerify() async throws {
        let folder = try makeSession(tracks: AudioTrack.standard)
        let recognizer = FakeRecognizer(byFile: [
            "track2.caf": [RecognizedPhrase(text: "Can you show where the forecast changed?", start: 1, end: 3.5)],
            "track3.caf": [
                // The microphone hears the remote line again: an echo, which the merger drops.
                RecognizedPhrase(text: "show where the forecast changed", start: 1.2, end: 3.4),
                RecognizedPhrase(text: "Yes. This number worries me.", start: 4, end: 7, tokens: words([
                    ("Yes.", 4.0, 4.3), (" This", 4.6, 4.8), (" number", 4.8, 5.2), (" worries", 5.2, 5.6), (" me.", 5.6, 6.0),
                ])),
            ],
        ])
        let transcriber = OnDeviceTranscriber(recognizer: recognizer,
                                              extractor: FakeExtractor(tracks: [2: audio(), 3: audio(offsetMs: 20)]))
        let report = try await transcriber.transcribeSession(folder: folder)

        XCTAssertEqual(recognizer.calls.all, ["track2.caf", "track3.caf"], "The mix is never read")
        XCTAssertEqual(report.tracks.map(\.speaker), [.others, .me])
        XCTAssertEqual(report.audioMs, 8_000)
        let transcript = try SessionStore.loadTranscript(folder: folder)
        XCTAssertEqual(transcript.map(\.text), ["Can you show where the forecast changed?", "Yes.", "This number worries me."])
        XCTAssertEqual(transcript.map(\.speaker), [.others, .me, .me])
        // Recording starts at 04:49:00.120. The microphone file starts 20 ms later.
        XCTAssertEqual(transcript[0].startedAt, UTCStamp("2026-12-17T04:49:01.120Z"))
        XCTAssertEqual(transcript[1].offsetMs, 4_020)

        let manifest = try SessionStore.load(folder: folder)
        XCTAssertEqual(manifest.transcript, SessionStore.transcriptName)
        XCTAssertEqual(manifest.moments.first?.saidAround?.count, 3, "The moment links the words around it")
        let verify = SessionVerifier.verify(folder: folder)
        XCTAssertTrue(verify.isValid, verify.issues.map { "\($0)" }.joined(separator: "\n"))
        let markdown = try String(contentsOf: folder.appendingPathComponent("SESSION.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("forecast"))
    }

    func testSilentTrackIsSkipped() async throws {
        let folder = try makeSession(tracks: [AudioTrack(index: 1, source: .system, speaker: .others),
                                              AudioTrack(index: 2, source: .microphone, speaker: .me)])
        let recognizer = FakeRecognizer(byFile: ["track2.caf": [RecognizedPhrase(text: "Only me.", start: 0, end: 1)]])
        let transcriber = OnDeviceTranscriber(recognizer: recognizer,
                                              extractor: FakeExtractor(tracks: [1: audio(peak: 0), 2: audio()]))
        let report = try await transcriber.transcribeSession(folder: folder)
        XCTAssertEqual(recognizer.calls.all, ["track2.caf"], "The silent track never reaches the recognizer")
        XCTAssertEqual(report.tracks.map(\.skippedAsSilent), [true, false])
        XCTAssertEqual(report.segments, 1)
    }

    func testMeetingTrackIsReadInsteadOfSystem() async throws {
        let folder = try makeSession(tracks: AudioTrack.standard + [AudioTrack(index: 4, source: .meeting)])
        let recognizer = FakeRecognizer(byFile: [
            "track2.caf": [RecognizedPhrase(text: "System line with a notification sound.", start: 0, end: 1)],
            "track4.caf": [RecognizedPhrase(text: "Meeting line.", start: 0, end: 1)],
        ])
        let transcriber = OnDeviceTranscriber(recognizer: recognizer, extractor: FakeExtractor(
            tracks: [2: audio(), 3: audio(peak: 0), 4: audio()]))
        try await transcriber.transcribeSession(folder: folder)
        XCTAssertEqual(recognizer.calls.all, ["track4.caf"], "System audio is not read when the meeting track has sound")
        XCTAssertEqual(try SessionStore.loadTranscript(folder: folder).map(\.text), ["Meeting line."])
    }

    func testSilentMeetingTrackFallsBackToSystem() async throws {
        let folder = try makeSession(tracks: AudioTrack.standard + [AudioTrack(index: 4, source: .meeting)])
        let recognizer = FakeRecognizer(byFile: [
            "track2.caf": [RecognizedPhrase(text: "System line.", start: 0, end: 1)],
        ])
        let transcriber = OnDeviceTranscriber(recognizer: recognizer, extractor: FakeExtractor(
            tracks: [2: audio(), 3: audio(peak: 0), 4: audio(peak: 0)]))
        let report = try await transcriber.transcribeSession(folder: folder)
        XCTAssertEqual(recognizer.calls.all, ["track2.caf"])
        XCTAssertEqual(report.tracks.map(\.index), [4, 2, 3])
        XCTAssertEqual(try SessionStore.loadTranscript(folder: folder).map(\.text), ["System line."])
    }

    func testRawSidecarIsReadInsteadOfTheRecording() async throws {
        let folder = try makeSession(tracks: AudioTrack.standard)
        let recording = try XCTUnwrap(SessionStore.load(folder: folder).recordings.first)
        let raw = RawAudio.url(folder: folder, recording: recording, source: .microphone)
        try FileManager.default.createDirectory(at: raw.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = FileManager.default.createFile(atPath: raw.path, contents: Data("pcm".utf8))
        XCTAssertEqual(raw.lastPathComponent, "recording_2026-12-17T04-49-00.120Z.microphone.caf")

        let recognizer = FakeRecognizer(byFile: [
            "track2.caf": [RecognizedPhrase(text: "From the compressed system track.", start: 0, end: 1)],
            "raw-microphone.caf": [RecognizedPhrase(text: "From the original microphone audio.", start: 2, end: 3)],
        ])
        let transcriber = OnDeviceTranscriber(recognizer: recognizer, extractor: FakeExtractor(
            tracks: [2: audio(), 3: audio()], files: [raw.lastPathComponent: audio()]))
        let report = try await transcriber.transcribeSession(folder: folder)
        XCTAssertEqual(recognizer.calls.all, ["track2.caf", "raw-microphone.caf"])
        XCTAssertEqual(report.tracks.map(\.input),
                       [recording.file, "raw/recording_2026-12-17T04-49-00.120Z.microphone.caf"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: raw.deletingLastPathComponent().path),
                       "The raw folder is deleted after the transcript is saved")
        XCTAssertEqual(try SessionStore.loadTranscript(folder: folder).map(\.text),
                       ["From the compressed system track.", "From the original microphone audio."])
    }

    func testRawAudioOlderThanSevenDaysIsPruned() throws {
        let fm = FileManager.default
        for name in ["old", "new"] {
            try fm.createDirectory(at: root.appendingPathComponent("\(name)/raw"), withIntermediateDirectories: true)
            _ = fm.createFile(atPath: root.appendingPathComponent("\(name)/raw/a.system.caf").path, contents: Data())
        }
        let eightDaysAgo = Date().addingTimeInterval(-8 * 24 * 3600)
        try fm.setAttributes([.creationDate: eightDaysAgo, .modificationDate: eightDaysAgo],
                             ofItemAtPath: root.appendingPathComponent("old/raw").path)
        XCTAssertEqual(RawAudio.pruneExpired(sessionsRoot: root), ["old"])
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("old/raw").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("new/raw/a.system.caf").path))
    }

    func testLateSentenceIsReadFromItsOwnPartAtItsRealTime() async throws {
        var envelope = [Float](repeating: 0, count: 14_800)
        for i in 14_500..<14_750 { envelope[i] = 0.2 }
        let track = ExtractedAudio(url: URL(fileURLWithPath: "/dev/null"), startOffsetMs: 0, durationMs: 296_000,
                                   peak: 0.4, envelope: envelope, envelopeFrameMs: 20)
        // The recognizer hears the sentence 0.5 s into the part.
        let recognizer = FakeRecognizer(byFile: ["part0.caf": [RecognizedPhrase(text: "Can you hear me?", start: 0.5, end: 2)]])
        let transcriber = OnDeviceTranscriber(recognizer: recognizer, extractor: FakeExtractor(tracks: [1: track]))
        let lines = try await transcriber.transcribe(audioFile: root.appendingPathComponent("call.m4a"),
                                                     speaker: .others, recordingStartedAt: recordingStart)
        XCTAssertEqual(recognizer.calls.all, ["part0.caf"], "The 290 s of zeros are not read")
        XCTAssertEqual(lines.map(\.text), ["Can you hear me?"])
        XCTAssertEqual(Double(lines[0].offsetMs), 290_000, accuracy: 30)
    }

    func testSessionWithoutRecordingFails() async throws {
        let anchor = ClockAnchor(utc: recordingStart, monotonicMs: 0)
        let store = try SessionStore(root: root, anchor: anchor, title: "No video")
        try store.finish(atMonotonicMs: 1_000)
        let transcriber = OnDeviceTranscriber(recognizer: FakeRecognizer(byFile: [:]), extractor: FakeExtractor(tracks: [:]))
        do {
            try await transcriber.transcribeSession(folder: store.folder)
            XCTFail("expected an error")
        } catch let error as TranscriptionError {
            XCTAssertEqual(error, .noRecording(store.folder.path))
        }
    }

    func testSeamTranscribesTheFirstTrack() async throws {
        let recognizer = FakeRecognizer(byFile: ["track1.caf": [RecognizedPhrase(text: "Hello.", start: 0.25, end: 1)]])
        let transcriber: any AudioTranscribing = OnDeviceTranscriber(
            recognizer: recognizer, extractor: FakeExtractor(tracks: [1: audio()]))
        let lines = try await transcriber.transcribe(audioFile: root.appendingPathComponent("a.m4a"), speaker: .me,
                                                     recordingStartedAt: recordingStart)
        XCTAssertEqual(lines, [TranscriptSegment(speaker: .me, startedAt: recordingStart.advanced(byMilliseconds: 250),
                                                 endedAt: recordingStart.advanced(byMilliseconds: 1_000),
                                                 offsetMs: 250, text: "Hello.")])
    }

    func testReportJSONHasRealTimeFactor() throws {
        let report = TranscriptionReport(folder: "/s", tracks: [], segments: 0, audioMs: 3_600_000, elapsedMs: 180_000)
        let json = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        XCTAssertTrue(json.contains("\"real_time_factor\":0.05"), json)
    }

    func testErrorsSayWhatToDo() {
        let message = TranscriptionError.unsupportedLocale("xx-XX", supported: ["en-US", "fr-FR"]).errorDescription ?? ""
        XCTAssertTrue(message.contains("annotate settings set transcriptLocale"))
        XCTAssertTrue(message.contains("en-US"))
    }
}
