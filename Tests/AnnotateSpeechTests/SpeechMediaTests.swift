#if canImport(AVFoundation)
@testable import AnnotateCore
@testable import AnnotateSpeech
import AVFoundation
import XCTest

// Tests with real media files. They run on macOS CI: no microphone and no
// speech model are needed. The SpeechAnalyzer test runs only on a real Mac.

/// Writes test media: tones and a movie with two audio tracks.
enum TestMedia {
    static func tone(_ url: URL, seconds: Double, hz: Double, amplitude: Double = 0.3) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            let data = buffer.floatChannelData![channel]
            for i in 0..<Int(frames) { data[i] = Float(amplitude * sin(2 * Double.pi * hz * Double(i) / 48_000)) }
        }
        try file.write(from: buffer)
    }

    /// Track 1: 2 s from 0 s (system audio). Track 2: 1 s from 1 s (microphone).
    static func twoTrackMovie(at url: URL, scratch: URL) async throws {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let a = scratch.appendingPathComponent("system.caf"), b = scratch.appendingPathComponent("mic.caf")
        try tone(a, seconds: 2, hz: 440)
        try tone(b, seconds: 1, hz: 660)
        let composition = AVMutableComposition()
        for (source, at) in [(a, 0.0), (b, 1.0)] {
            let asset = AVURLAsset(url: source)
            let track = try await asset.loadTracks(withMediaType: .audio)[0]
            let range = try await track.load(.timeRange)
            let target = composition.addMutableTrack(withMediaType: .audio,
                                                     preferredTrackID: kCMPersistentTrackID_Invalid)!
            try target.insertTimeRange(range, of: track, at: CMTime(seconds: at, preferredTimescale: 48_000))
        }
        let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!
        try? FileManager.default.removeItem(at: url)
        try await export.export(to: url, as: .mov)
    }
}

final class AVAudioExtractorTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("extract-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testExtractsEachTrackAs16kMono() async throws {
        let movie = dir.appendingPathComponent("two.mov")
        try await TestMedia.twoTrackMovie(at: movie, scratch: dir.appendingPathComponent("src"))
        let extractor = AVAudioExtractor()

        let system = try await extractor.extract(from: movie, audioTrackIndex: 1, to: dir.appendingPathComponent("1.caf"))
        let mic = try await extractor.extract(from: movie, audioTrackIndex: 2, to: dir.appendingPathComponent("2.caf"))

        XCTAssertEqual(system.startOffsetMs, 0)
        XCTAssertEqual(Double(system.durationMs), 2_000, accuracy: 50)
        // The microphone track ends at 2 s, whether the reader starts it at 0 s or at 1 s.
        XCTAssertEqual(Double(mic.startOffsetMs + mic.durationMs), 2_000, accuracy: 50)
        for audio in [system, mic] {
            let file = try AVAudioFile(forReading: audio.url)
            XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
            XCTAssertEqual(file.fileFormat.channelCount, 1)
            XCTAssertEqual(Double(file.length) / 16, Double(audio.durationMs), accuracy: 50)
            // A stereo source mixed to mono: the level stays in the range of the source.
            XCTAssertGreaterThan(audio.peak, 0.2)
            XCTAssertLessThan(audio.peak, 0.5)
            XCTAssertFalse(audio.isSilent)
        }
    }

    /// A recorded MP4 starts each audio track with an empty edit. The
    /// extracted file must keep that gap, or every line is early by it.
    func testTrackThatStartsLateKeepsItsPosition() async throws {
        let movie = dir.appendingPathComponent("late.mov")
        try await TestMedia.twoTrackMovie(at: movie, scratch: dir.appendingPathComponent("src"))
        let mic = try await AVAudioExtractor().extract(from: movie, audioTrackIndex: 2,
                                                        to: dir.appendingPathComponent("mic.caf"))
        let file = try AVAudioFile(forReading: mic.url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        let firstSound = try XCTUnwrap(samples.firstIndex { abs($0) > 0.01 })
        // The tone starts 1 s into the recording, after an empty edit.
        let soundAtMs = mic.startOffsetMs + Int64(Double(firstSound) / 16)
        XCTAssertEqual(Double(soundAtMs), 1_000, accuracy: 20)
        // The level envelope shows the same start: 20 ms frames, silent before 1 s.
        let firstLoudFrame = try XCTUnwrap(mic.envelope.firstIndex { $0 > 0.05 })
        XCTAssertEqual(Double(firstLoudFrame * mic.envelopeFrameMs), 1_000, accuracy: 40)
    }

    func testSliceCopiesATimeRange() async throws {
        let wav = dir.appendingPathComponent("tone.caf")
        try TestMedia.tone(wav, seconds: 2, hz: 440)
        let extractor = AVAudioExtractor()
        let audio = try await extractor.extract(from: wav, audioTrackIndex: 1, to: dir.appendingPathComponent("x.caf"))
        let part = try extractor.slice(audio.url, from: 0.5, to: 1.25, output: dir.appendingPathComponent("part.caf"))
        let file = try AVAudioFile(forReading: part)
        XCTAssertEqual(Double(file.length) / 16_000, 0.75, accuracy: 0.01)
    }

    func testSilenceIsDetected() async throws {
        let wav = dir.appendingPathComponent("silence.caf")
        try TestMedia.tone(wav, seconds: 1, hz: 440, amplitude: 0)
        let audio = try await AVAudioExtractor().extract(from: wav, audioTrackIndex: 1,
                                                          to: dir.appendingPathComponent("out.caf"))
        XCTAssertTrue(audio.isSilent)
    }

    func testMissingTrackAndMissingFile() async throws {
        let wav = dir.appendingPathComponent("one.caf")
        try TestMedia.tone(wav, seconds: 0.5, hz: 440)
        do {
            _ = try await AVAudioExtractor().extract(from: wav, audioTrackIndex: 2, to: dir.appendingPathComponent("x.caf"))
            XCTFail("expected an error")
        } catch let error as TranscriptionError {
            XCTAssertEqual(error, .trackNotFound(file: "one.caf", index: 2))
        }
        do {
            _ = try await AVAudioExtractor().extract(from: dir.appendingPathComponent("nope.mp4"), audioTrackIndex: 1,
                                                     to: dir.appendingPathComponent("y.caf"))
            XCTFail("expected an error")
        } catch is TranscriptionError {}
    }

    /// Real extractor, fake recognizer: the whole session path without a speech model.
    func testSessionWithRealMediaPassesVerify() async throws {
        let anchor = ClockAnchor(utc: UTCStamp("2026-12-17T04:48:59.120Z")!, monotonicMs: 10_000)
        let store = try SessionStore(root: dir, anchor: anchor, title: "Media")
        let file = try store.recordingStarted(atMonotonicMs: 11_000, ext: "mov", audioTracks: [
            AudioTrack(index: 1, source: .system, speaker: .others),
            AudioTrack(index: 2, source: .microphone, speaker: .me),
        ])
        try await TestMedia.twoTrackMovie(at: file, scratch: dir.appendingPathComponent("src"))
        try store.finish(atMonotonicMs: 14_000)

        let recognizer = FakeRecognizer(byFile: [
            "track1.caf": [RecognizedPhrase(text: "Can you show where the forecast changed?", start: 0.5, end: 1.5)],
            "track2.caf": [RecognizedPhrase(text: "This number worries me.", start: 0.2, end: 0.8)],
        ])
        let report = try await OnDeviceTranscriber(recognizer: recognizer, extractor: AVAudioExtractor())
            .transcribeSession(folder: store.folder)
        XCTAssertEqual(report.segments, 2)
        let transcript = try SessionStore.loadTranscript(folder: store.folder)
        // Recording starts at 04:49:00.120. The system line is 0.5 s into track 1.
        XCTAssertEqual(transcript.first { $0.speaker == .others }?.startedAt, UTCStamp("2026-12-17T04:49:00.620Z"))
        // The microphone track ends at 2 s, so its line is at most 2 s into the recording.
        let mine = try XCTUnwrap(transcript.first { $0.speaker == .me })
        XCTAssertLessThanOrEqual(mine.offsetMs, 2_000)
        let verify = SessionVerifier.verify(folder: store.folder)
        XCTAssertTrue(verify.isValid, verify.issues.map { "\($0)" }.joined(separator: "\n"))
    }
}

#if canImport(Speech)
final class AppleSpeechRecognizerTests: XCTestCase {
    /// Real SpeechAnalyzer run. It needs the speech model, so it runs only
    /// when ANNOTATE_SPEECH_E2E=1 (spike 4 sets it on a real Mac).
    func testRealTranscriptionOfSpokenAudio() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANNOTATE_SPEECH_E2E"] == "1",
                          "Set ANNOTATE_SPEECH_E2E=1 to run SpeechAnalyzer")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let aiff = dir.appendingPathComponent("say.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", aiff.path, "Can you show where the forecast changed? This number worries me."]
        try say.run()
        say.waitUntilExit()

        let start = UTCStamp("2026-12-17T04:49:00.120Z")!
        let transcriber = OnDeviceTranscriber(recognizer: AppleSpeechRecognizer(priority: .userInitiated),
                                              extractor: AVAudioExtractor(), locale: "en-US")
        let lines = try await transcriber.transcribe(audioFile: aiff, speaker: .others, recordingStartedAt: start)
        let text = lines.map(\.text).joined(separator: " ").lowercased()
        XCTAssertTrue(text.contains("forecast"), text)
        XCTAssertGreaterThanOrEqual(lines.count, 2, "Two sentences give two lines")
        XCTAssertLessThan(lines.first?.offsetMs ?? .max, 1_000)
    }

    /// A phone participant says one sentence after 290 s of exact zeros.
    /// The transcriber cuts the silence away, so the sentence is found at 290 s.
    func testShortSentenceAfterLongSilence() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANNOTATE_SPEECH_E2E"] == "1",
                          "Set ANNOTATE_SPEECH_E2E=1 to run SpeechAnalyzer")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let aiff = dir.appendingPathComponent("say.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", aiff.path, "Sorry, I was on mute. Can you hear me now?"]
        try say.run()
        say.waitUntilExit()

        // 290 s of zeros, then the sentence, as 16 kHz mono float.
        let speech = try AVAudioFile(forReading: aiff)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: speech.processingFormat.sampleRate,
                                   channels: 1, interleaved: false)!
        let long = dir.appendingPathComponent("long.caf")
        let out = try AVAudioFile(forWriting: long, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                  interleaved: false)
        let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 290))!
        silence.frameLength = silence.frameCapacity
        try out.write(from: silence)
        let words = AVAudioPCMBuffer(pcmFormat: speech.processingFormat, frameCapacity: AVAudioFrameCount(speech.length))!
        try speech.read(into: words)
        try out.write(from: words)
        out.close()

        let transcriber = OnDeviceTranscriber(recognizer: AppleSpeechRecognizer(priority: .userInitiated),
                                              extractor: AVAudioExtractor(), locale: "en-US")
        let lines = try await transcriber.transcribe(audioFile: long, speaker: .others,
                                                     recordingStartedAt: UTCStamp("2026-12-17T04:49:00.120Z")!)
        let text = lines.map(\.text).joined(separator: " ").lowercased()
        XCTAssertTrue(text.contains("hear me"), text)
        XCTAssertEqual(Double(lines.first?.offsetMs ?? 0), 290_000, accuracy: 500)
    }
}
#endif
#endif
