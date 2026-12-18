import AnnotateCore
import AVFoundation
import CoreMedia
import XCTest
@testable import AnnotateCapture

final class VideoSizeTests: XCTestCase {
    private func check(_ w: Int, _ h: Int, _ ew: Int, _ eh: Int, file: StaticString = #filePath, line: UInt = #line) {
        let s = VideoSize.capped(width: w, height: h, maxLongEdge: 2560)
        XCTAssertEqual(s.width, ew, file: file, line: line)
        XCTAssertEqual(s.height, eh, file: file, line: line)
    }

    func testLongEdgeIsCapped() {
        check(3840, 2160, 2560, 1440)
        check(5120, 2880, 2560, 1440)
        check(2160, 3840, 1440, 2560)
    }

    func testSmallDisplaysKeepTheirSize() {
        check(1920, 1080, 1920, 1080)
        check(2560, 1600, 2560, 1600)
    }

    func testResultsAreEven() {
        let s = VideoSize.capped(width: 3456, height: 2234, maxLongEdge: 2560)
        XCTAssertEqual(s.width, 2560)
        XCTAssertEqual(s.height % 2, 0)
        XCTAssertEqual(Double(s.height), 2234 * 2560 / 3456, accuracy: 2)
        let odd = VideoSize.capped(width: 1001, height: 501, maxLongEdge: 2560)
        XCTAssertEqual(odd.width % 2, 0)
        XCTAssertEqual(odd.height % 2, 0)
    }

    func testBitRateFor1440p() {
        let rate = RecordingSettings().bitRate(width: 2560, height: 1440, codec: .hevc)
        XCTAssertEqual(Double(rate), 7_741_440, accuracy: 1)
    }
}

final class ClockTests: XCTestCase {
    /// Video frames carry host time. Pen events use `MonotonicClock`. They
    /// must be one clock, or moments drift against the video.
    func testHostTimeIsTheMonotonicClock() {
        let a = MonotonicClock.nowMs()
        let host = HostTime.milliseconds(HostTime.now())
        let b = MonotonicClock.nowMs()
        XCTAssertGreaterThanOrEqual(host, a - 2)
        XCTAssertLessThanOrEqual(host, b + 2)
    }
}

final class ResamplerTests: XCTestCase {
    private func tone(rate: Double, channels: AVAudioChannelCount, frames: Int, start: Int64) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        pcm.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let v = Float(sin(2 * .pi * 440 * Double(start + Int64(i)) / rate))
            for c in 0..<Int(channels) { pcm.floatChannelData![c][i] = v }
        }
        let pts = CMTime(value: 1_000 * CMTimeValue(rate), timescale: CMTimeScale(rate))
            + CMTime(value: start, timescale: CMTimeScale(rate))
        return try AudioBuffers.sampleBuffer(from: pcm, presentationTime: pts)
    }

    private func run(rate: Double, channels: AVAudioChannelCount, outChannels: AVAudioChannelCount)
        throws -> (frames: Int64, last: CMTime?, resampler: AudioResampler) {
        let r = AudioResampler(sampleRate: 48_000, channels: outChannels,
                               report: AudioTrackReport(source: "test", index: 1))
        var total: Int64 = 0
        var last: CMTime?
        let chunk = Int(rate / 50)
        for i in 0..<50 {
            if let out = try r.process(tone(rate: rate, channels: channels, frames: chunk, start: Int64(i * chunk))) {
                let fmt = CMSampleBufferGetFormatDescription(out).flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
                XCTAssertEqual(fmt?.mSampleRate, 48_000)
                XCTAssertEqual(fmt?.mChannelsPerFrame, outChannels)
                let pts = CMSampleBufferGetPresentationTimeStamp(out)
                if let last { XCTAssertGreaterThan(pts, last) }
                last = pts
                total += Int64(CMSampleBufferGetNumSamples(out))
            }
        }
        return (total, last, r)
    }

    func testSystemAudioAt44kBecomes48k() throws {
        let result = try run(rate: 44_100, channels: 2, outChannels: 2)
        XCTAssertEqual(Double(result.frames), 48_000, accuracy: 600)
        XCTAssertEqual(result.resampler.report.inputSampleRates, [44_100])
        XCTAssertEqual(result.resampler.report.gaps, 0)
        XCTAssertLessThan(result.resampler.report.maxDriftMs, 1)
    }

    func testClockDriftReanchorsToTheInputTime() throws {
        let r = AudioResampler(sampleRate: 48_000, channels: 2, report: AudioTrackReport(source: "test", index: 1))
        for i in 0..<10 {
            _ = try r.process(tone(rate: 48_000, channels: 2, frames: 480, start: Int64(i * 480)))
        }
        XCTAssertEqual(r.report.driftResets, 0)
        // The device clock jumps 30 ms ahead: under the 100 ms gap limit,
        // over the 20 ms drift limit.
        let jumped = Int64(10 * 480 + 1_440)
        let out = try XCTUnwrap(r.process(tone(rate: 48_000, channels: 2, frames: 480, start: jumped)))
        XCTAssertEqual(r.report.driftResets, 1)
        XCTAssertEqual(r.report.gaps, 0)
        let expected = CMTime(value: 1_000 * 48_000 + jumped, timescale: 48_000)
        XCTAssertEqual(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(out)), CMTimeGetSeconds(expected),
                       accuracy: 0.001)
    }

    func testAirPodsMicrophoneAt24kBecomes48kMono() throws {
        let result = try run(rate: 24_000, channels: 1, outChannels: 1)
        XCTAssertEqual(Double(result.frames), 48_000, accuracy: 600)
    }

    func testFormatChangeAndGapReanchor() throws {
        let r = AudioResampler(sampleRate: 48_000, channels: 1, report: AudioTrackReport(source: "mic", index: 2))
        _ = try r.process(tone(rate: 48_000, channels: 1, frames: 960, start: 0))
        _ = try r.process(tone(rate: 48_000, channels: 1, frames: 960, start: 960))
        // Half a second of nothing, then the same format.
        _ = try r.process(tone(rate: 48_000, channels: 1, frames: 960, start: 24_000))
        XCTAssertEqual(r.report.gaps, 1)
        // AirPods switch to 24 kHz.
        _ = try r.process(tone(rate: 24_000, channels: 1, frames: 480, start: 12_960))
        XCTAssertEqual(r.report.formatChanges, 1)
        XCTAssertEqual(r.report.inputSampleRates, [48_000, 24_000])
    }

    func testSilence() throws {
        let r = AudioResampler(sampleRate: 48_000, channels: 2, report: AudioTrackReport(source: "system", index: 1))
        let buffer = try r.silence(frames: 4800, at: CMTime(value: 5, timescale: 1))
        XCTAssertEqual(CMSampleBufferGetNumSamples(buffer), 4800)
        let pcm = try XCTUnwrap(AudioBuffers.pcmBuffer(from: buffer))
        let value = pcm.floatChannelData![1][4799]
        XCTAssertEqual(value, 0)
    }

    /// Output times count the samples, so a sample that gets lost moves all later sound.
    /// `AVAudioConverter` keeps what it did not ask for, and takes no new input until it is used.
    func testALargeBufferLosesNoSamples() throws {
        for (rate, channels, interleaved) in [(44_100.0, 2, false), (24_000.0, 1, false), (48_000.0, 2, false), (44_100.0, 2, true)] {
            for large in [0.02, 0.1, 0.15, 0.2, 0.3, 1.2] {
                let r = AudioResampler(sampleRate: 48_000, channels: 2, report: AudioTrackReport(source: "test", index: 1))
                let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                                         channels: AVAudioChannelCount(channels), interleaved: interleaved))
                let start = CMTime(value: 480_000, timescale: 48_000)
                let click = Int(1.5 * rate)
                var sent = 0, got = 0
                var heard: Double?
                var buffers = 0
                while Double(sent) / rate < 2 {
                    // The third buffer is the large one: the converter already runs.
                    let count = Int((buffers == 2 ? large : 0.02) * rate)
                    buffers += 1
                    let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
                    pcm.frameLength = AVAudioFrameCount(count)
                    let data = try XCTUnwrap(pcm.floatChannelData)
                    for c in 0..<channels {
                        for i in 0..<count { data[c][i * pcm.stride] = (click..<click + Int(rate * 0.005)).contains(sent + i) ? 0.5 : 0 }
                    }
                    let time = start + CMTime(value: CMTimeValue(sent), timescale: CMTimeScale(rate))
                    sent += count
                    guard let out = try r.process(AudioBuffers.sampleBuffer(from: pcm, presentationTime: time)),
                          let converted = try AudioBuffers.pcmBuffer(from: out), let samples = converted.floatChannelData else { continue }
                    let at = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(out) - start)
                    if heard == nil, let i = (0..<Int(converted.frameLength)).first(where: { abs(samples[0][$0]) > 0.15 }) {
                        heard = at + Double(i) / 48_000
                    }
                    got += Int(converted.frameLength)
                    let behind = Double(sent) / rate - Double(got) / 48_000
                    XCTAssertLessThan(behind, 0.002, "\(Int(rate)) Hz, \(large) s: the converter keeps \(behind) s")
                }
                XCTAssertEqual(try XCTUnwrap(heard), 1.5, accuracy: 0.001, "\(Int(rate)) Hz, one buffer of \(large) s")
            }
        }
    }
}

final class MixerTests: XCTestCase {
    private func constant(_ value: Float, channels: AVAudioChannelCount, frames: Int, atSample: Int64) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: false)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        pcm.frameLength = AVAudioFrameCount(frames)
        for c in 0..<Int(channels) { pcm.floatChannelData![c].update(repeating: value, count: frames) }
        return try AudioBuffers.sampleBuffer(from: pcm, presentationTime: CMTime(value: 48_000 * 100 + atSample, timescale: 48_000))
    }

    private let origin = CMTime(value: 100, timescale: 1)

    func testMixWaitsForBothSidesThenSums() throws {
        let mixer = AudioMixer(origin: origin, sources: [.systemAudio, .microphone])
        try mixer.add(constant(0.25, channels: 2, frames: 960, atSample: 0), from: .systemAudio)
        XCTAssertNil(try mixer.drain(), "the microphone has not reached sample 0 yet, and the lag is under 300 ms")
        try mixer.add(constant(0.4, channels: 1, frames: 480, atSample: 0), from: .microphone)
        let out = try XCTUnwrap(mixer.drain())
        XCTAssertEqual(CMSampleBufferGetNumSamples(out), 480)
        XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(out), origin)
        let pcm = try XCTUnwrap(AudioBuffers.pcmBuffer(from: out))
        let first = pcm.floatChannelData![0][0], last = pcm.floatChannelData![1][479]
        // 0.25 + 0.4 stays below the limiter knee, so the sum is exact.
        XCTAssertEqual(first, 0.65, accuracy: 1e-6)
        XCTAssertEqual(last, 0.65, accuracy: 1e-6)
        withExtendedLifetime(pcm) {}
        let rest = try XCTUnwrap(mixer.drain(final: true))
        XCTAssertEqual(CMSampleBufferGetNumSamples(rest), 480)
        let restPCM = try XCTUnwrap(AudioBuffers.pcmBuffer(from: rest))
        let restValue = restPCM.floatChannelData![0][0]
        XCTAssertEqual(restValue, 0.25, accuracy: 1e-6)
    }

    func testASilentMicrophoneDoesNotHoldTheMixBack() throws {
        let mixer = AudioMixer(origin: origin, sources: [.systemAudio, .microphone])
        // One second of system audio, no microphone at all.
        try mixer.add(constant(0.1, channels: 2, frames: 48_000, atSample: 0), from: .systemAudio)
        let out = try XCTUnwrap(mixer.drain())
        XCTAssertEqual(CMSampleBufferGetNumSamples(out), 48_000 - 14_400, "emits all but the 300 ms lag window")
    }

    func testLateSamplesAreDroppedFromTheMix() throws {
        let mixer = AudioMixer(origin: origin, sources: [.systemAudio, .microphone])
        try mixer.add(constant(0.1, channels: 2, frames: 48_000, atSample: 0), from: .systemAudio)
        _ = try mixer.drain()
        try mixer.add(constant(0.1, channels: 1, frames: 960, atSample: 0), from: .microphone)
        XCTAssertEqual(mixer.lateFrames, 960)
    }

    func testExactZerosAreNoSound() throws {
        XCTAssertFalse(ScreenCaptureSource.hasSound(try constant(0, channels: 2, frames: 480, atSample: 0)))
        // -70 dBFS still counts as sound: a quiet but working tap.
        XCTAssertTrue(ScreenCaptureSource.hasSound(try constant(0.000_316, channels: 2, frames: 480, atSample: 0)))
    }

    func testClipsToUnitRange() throws {
        let mixer = AudioMixer(origin: origin, sources: [.systemAudio, .microphone])
        try mixer.add(constant(0.9, channels: 2, frames: 100, atSample: 0), from: .systemAudio)
        try mixer.add(constant(0.9, channels: 1, frames: 100, atSample: 0), from: .microphone)
        let pcm = try XCTUnwrap(AudioBuffers.pcmBuffer(from: XCTUnwrap(mixer.drain())))
        let value = pcm.floatChannelData![0][50]
        XCTAssertLessThanOrEqual(value, SoftLimiter.ceiling, "headroom below full scale for AAC")
        XCTAssertGreaterThan(value, 0.8)
        XCTAssertLessThanOrEqual(SoftLimiter.apply(5), SoftLimiter.ceiling)
        XCTAssertEqual(SoftLimiter.apply(0.5), 0.5, "quiet samples pass unchanged")
        XCTAssertEqual(SoftLimiter.apply(-3), -SoftLimiter.apply(3))
    }
}

final class RecorderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-capture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private final class Box: @unchecked Sendable {
        let store: SessionStore
        var started: ScreenRecorder.Started?
        init(_ store: SessionStore) { self.store = store }
    }

    private func makeRecorder(_ settings: RecordingSettings = .init(),
                              options: SyntheticCaptureSource.Options = .init()) throws -> (ScreenRecorder, Box) {
        let box = Box(try SessionStore(root: root, anchor: MonotonicClock.anchor(), title: "Capture test"))
        let recorder = ScreenRecorder(source: SyntheticCaptureSource(options: options), settings: settings) { started in
            box.started = started
            return try box.store.recordingStarted(
                atMonotonicMs: started.hostMs, widthPx: started.size.width, heightPx: started.size.height,
                codec: started.codec.manifestName, audioTracks: started.audioTracks)
        }
        return (recorder, box)
    }

    func testRecordingWithTheMeetingTrackPassesVerify() async throws {
        var settings = RecordingSettings()
        settings.meetingAudio = true
        let (recorder, box) = try makeRecorder(settings)
        try await recorder.start()
        try await Task.sleep(for: .seconds(2))
        let result = try await recorder.stop()
        let manifest = try box.store.finish(atMonotonicMs: result.endedHostMs)

        let report = SessionVerifier.verify(folder: box.store.folder)
        XCTAssertTrue(report.isValid, "\(report.issues)")
        XCTAssertEqual(manifest.recordings.count, 1)
        let recording = try XCTUnwrap(manifest.recordings.first)
        // Frame 0 of the video is the UTC start of the recording.
        XCTAssertEqual(recording.startedAt, box.store.anchor.utc(atMonotonicMs: result.startedHostMs))
        XCTAssertEqual(recording.file, result.file.lastPathComponent)
        XCTAssertEqual(recording.widthPx, 1920)
        XCTAssertEqual(recording.audioTracks.map(\.source), [.mix, .system, .microphone, .meeting])

        let media = try await MediaInspector.inspect(result.file)
        XCTAssertTrue(media.playable)
        XCTAssertEqual(media.videoTracks.count, 1)
        XCTAssertEqual(media.audioTracks.count, 4)
        XCTAssertEqual(media.audioTracks.map(\.sampleRate), [48_000, 48_000, 48_000, 48_000])
        XCTAssertEqual(media.audioTracks.map(\.channels), [2, 2, 1, 2])
        XCTAssertEqual(media.audioTracks.map(\.codec), ["aac", "aac", "aac", "aac"])
        XCTAssertTrue(result.optimized)
        XCTAssertTrue(try Remuxer.isFastStart(result.file))
        // A slow CI VM delivers fewer synthetic frames; check the range, not
        // the exact wall time.
        let videoSeconds = try XCTUnwrap(media.videoTracks.first?.durationSeconds)
        XCTAssertGreaterThan(videoSeconds, 1.0)
        XCTAssertLessThan(videoSeconds, 3.5)
        XCTAssertTrue(["hvc1", "hev1", "avc1"].contains(media.videoTracks.first?.codec ?? ""), "\(media.tracks)")
        XCTAssertGreaterThan(result.videoFrames, 10)
        for audio in result.audio {
            XCTAssertEqual(Double(audio.frames), 48_000 * Double(result.durationMs) / 1000, accuracy: 9_600, "\(audio)")
            XCTAssertFalse(audio.silenceFilled)
        }
        print("recording: \(result)")
    }

    func testDisabledMicrophoneStillWritesTrackTwo() async throws {
        var settings = RecordingSettings()
        settings.microphone = false
        let (recorder, _) = try makeRecorder(settings)
        try await recorder.start()
        try await Task.sleep(for: .seconds(1))
        let result = try await recorder.stop()
        XCTAssertEqual(result.audio.map(\.silenceFilled), [false, false, true])
        let media = try await MediaInspector.inspect(result.file)
        XCTAssertEqual(media.audioTracks.count, 3, "three tracks by default")
    }

    func testRetinaDisplayIsCappedTo2560() async throws {
        var options = SyntheticCaptureSource.Options()
        options.width = 3456
        options.height = 2234
        let (recorder, box) = try makeRecorder(options: options)
        try await recorder.start()
        try await Task.sleep(for: .milliseconds(500))
        let result = try await recorder.stop()
        XCTAssertEqual(result.size.width, 2560)
        XCTAssertEqual(box.started?.size, result.size)
        let media = try await MediaInspector.inspect(result.file)
        XCTAssertEqual(media.videoTracks.first?.width, 2560)
    }

    /// A process killed during a recording leaves the file as it was at that
    /// instant. A copy taken mid-recording is that file.
    func testKilledRecordingPlays() async throws {
        var settings = RecordingSettings()
        settings.fragmentIntervalSeconds = 0.5
        let (recorder, _) = try makeRecorder(settings)
        try await recorder.start()
        try await Task.sleep(for: .seconds(3))
        let live = try XCTUnwrap(recorder.liveFileURL)
        let snapshot = root.appendingPathComponent("killed.mp4")
        try FileManager.default.copyItem(at: live, to: snapshot)
        _ = try await recorder.stop()

        let media = try await MediaInspector.inspect(snapshot)
        print("killed copy: \(media)")
        XCTAssertTrue(media.playable)
        XCTAssertEqual(media.audioTracks.count, 3)
        XCTAssertGreaterThan(try XCTUnwrap(media.videoTracks.first?.durationSeconds), 1.5)
        // The CI runner draws 10 to 30 synthetic frames per second, so the
        // count varies. The check is that the cut file decodes.
        let frames = try await MediaInspector.decodeVideo(snapshot)
        XCTAssertGreaterThan(frames, 10)
    }

    /// A crash cut the file mid-fragment. Recovery cuts it after the last
    /// whole fragment, rewrites it, and closes the session at its length.
    func testCrashCutRecordingIsSalvaged() async throws {
        var settings = RecordingSettings()
        settings.fragmentIntervalSeconds = 0.5
        let (recorder, box) = try makeRecorder(settings)
        try await recorder.start()
        try await Task.sleep(for: .seconds(3))
        let live = try XCTUnwrap(recorder.liveFileURL)
        let snapshot = try Data(contentsOf: live)
        let raws = [AudioTrack.Source.system, .microphone].map { RawAudioFiles.url(recording: live, source: $0) }
        let rawCopies = try raws.map { try Data(contentsOf: $0) }
        _ = try await recorder.stop()

        // The process died here: the file as it was, plus half a fragment.
        var cut = snapshot
        cut.append(contentsOf: [0, 0, 0x40, 0, 0x6D, 0x6F, 0x6F, 0x66] + [UInt8](repeating: 7, count: 300))
        try cut.write(to: live)
        for (url, data) in zip(raws, rawCopies) { try data.write(to: url) }
        XCTAssertNotNil(try RecordingSalvage.wholeFragmentsEnd(live))

        let open = try XCTUnwrap(CrashRecovery.openSession(folder: box.store.folder))
        let report = try await CrashSalvage.recover(open)
        let outcome = try XCTUnwrap(report.recordings[live.lastPathComponent])
        print("salvage: \(outcome.steps)")
        XCTAssertEqual(outcome.file, live)
        XCTAssertGreaterThan(try XCTUnwrap(outcome.durationMs), 1_500)
        XCTAssertTrue(try Remuxer.isFastStart(live))
        let media = try await MediaInspector.inspect(live)
        XCTAssertTrue(media.playable)
        XCTAssertEqual(media.audioTracks.count, 3)
        let frames = try await MediaInspector.decodeVideo(live)
        XCTAssertGreaterThan(frames, 10)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: live.deletingLastPathComponent().appendingPathComponent("raw")
                .appendingPathComponent(live.deletingPathExtension().lastPathComponent + ".crashed.mp4").path))

        let recording = try XCTUnwrap(report.manifest.recordings.first)
        XCTAssertEqual(recording.durationMs, outcome.durationMs)
        XCTAssertEqual(SessionVerifier.verify(folder: box.store.folder).errors, [])
        XCTAssertNil(CrashRecovery.openSession(folder: box.store.folder))
    }

    /// No video survives: the raw sidecars become an audio file.
    func testCrashWithNoVideoKeepsTheAudio() async throws {
        let (recorder, box) = try makeRecorder()
        try await recorder.start()
        try await Task.sleep(for: .seconds(2))
        let live = try XCTUnwrap(recorder.liveFileURL)
        let raws = [AudioTrack.Source.system, .microphone].map { RawAudioFiles.url(recording: live, source: $0) }
        let rawCopies = try raws.map { try Data(contentsOf: $0) }
        _ = try await recorder.stop()

        // Only the first 100 bytes of the video reached the disk.
        try Data(try Data(contentsOf: live).prefix(100)).write(to: live)
        for (url, data) in zip(raws, rawCopies) { try data.write(to: url) }

        let open = try XCTUnwrap(CrashRecovery.openSession(folder: box.store.folder))
        let report = try await CrashSalvage.recover(open)
        let outcome = try XCTUnwrap(report.recordings[live.lastPathComponent])
        print("salvage: \(outcome.steps)")
        XCTAssertEqual(outcome.file.pathExtension, "m4a")
        XCTAssertGreaterThan(try XCTUnwrap(outcome.durationMs), 1_000)
        let media = try await MediaInspector.inspect(outcome.file)
        XCTAssertEqual(media.videoTracks.count, 0)
        XCTAssertGreaterThan(media.audioTracks.count, 0)
        XCTAssertEqual(media.audioTracks.count, 3, "mix, system, microphone")
        let recording = try XCTUnwrap(report.manifest.recordings.first)
        XCTAssertEqual(recording.file, outcome.file.lastPathComponent)
        XCTAssertEqual(recording.audioTracks.map(\.source), [.mix, .system, .microphone])
        XCTAssertEqual(recording.audioTracks.map(\.index), [1, 2, 3])
        XCTAssertNil(recording.codec)
        XCTAssertEqual(recording.durationMs, outcome.durationMs)
        let stem = live.deletingPathExtension().lastPathComponent
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.deletingLastPathComponent()
            .appendingPathComponent("raw/\(stem).crashed.mp4").path), "the cut video is kept in raw/")
        XCTAssertTrue(FileManager.default.fileExists(atPath: raws[1].path), "the sidecars stay for the transcript")
    }

    func testExtractEachAudioTrack() async throws {
        let (recorder, box) = try makeRecorder()
        try await recorder.start()
        try await Task.sleep(for: .seconds(1))
        let result = try await recorder.stop()
        let manifest = try box.store.finish(atMonotonicMs: result.endedHostMs)
        let recording = try XCTUnwrap(manifest.recordings.first)
        let files = try await AudioTrackExtractor.extractAll(recording: recording, sessionFolder: box.store.folder,
                                                             to: root)
        XCTAssertEqual(files.map(\.track.source), [.mix, .system, .microphone])
        let suffixes = [".track1-mix.m4a", ".track2-system.m4a", ".track3-microphone.m4a"]
        for (i, file) in files.enumerated() {
            XCTAssertTrue(file.file.lastPathComponent.hasSuffix(suffixes[i]))
            let media = try await MediaInspector.inspect(file.file)
            XCTAssertEqual(media.audioTracks.count, 1)
            XCTAssertEqual(media.videoTracks.count, 0)
            XCTAssertEqual(media.audioTracks.first?.sampleRate, 48_000)
            XCTAssertEqual(media.audioTracks.first?.channels, i == 2 ? 1 : 2)
            XCTAssertEqual(media.durationSeconds, Double(result.durationMs) / 1000, accuracy: 0.3)
        }
    }

    /// Reads a mono or stereo track as float samples of channel 0.
    private func samples(of url: URL, audioTrack index: Int) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .audio)[index - 1]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 48_000,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var all: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / 4)
            _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            all += chunk
        }
        return all
    }

    private func rms(_ s: [Float], from: Double, to: Double) -> Float {
        let a = max(0, Int(from * 48_000)), b = min(s.count, Int(to * 48_000))
        guard b > a else { return -1 }
        return (s[a..<b].reduce(0) { $0 + $1 * $1 } / Float(b - a)).squareRoot()
    }

    /// macOS sends no system audio while nothing plays. The break must stay a
    /// break of silence in tracks 1 and 2, and later audio must stay at its time.
    func testABreakInSystemAudioKeepsTheTimeline() async throws {
        var options = SyntheticCaptureSource.Options()
        options.systemAudioBreaks = [1.0...2.0]
        var settings = RecordingSettings()
        settings.microphone = false
        settings.meetingAudio = false
        let (recorder, _) = try makeRecorder(settings, options: options)
        try await recorder.start()
        try await Task.sleep(for: .seconds(3.5))
        let result = try await recorder.stop()
        let seconds = Double(result.durationMs) / 1000

        for index in [1, 2] {
            let s = try await samples(of: result.file, audioTrack: index)
            // AAC adds up to a few thousand frames of priming and padding.
            XCTAssertEqual(Double(s.count) / 48_000, seconds, accuracy: 0.1, "track \(index) length")
            // The synthetic source starts a little before frame 0, so the break
            // is at 1.0 s to 2.0 s minus that lead. Test well inside each part.
            XCTAssertGreaterThan(rms(s, from: 0.3, to: 0.7), 0.05, "track \(index) before the break")
            XCTAssertLessThan(rms(s, from: 1.3, to: 1.7), 0.01, "track \(index) in the break")
            XCTAssertGreaterThan(rms(s, from: 2.5, to: 3.0), 0.05, "track \(index) after the break")
        }
        let system = try XCTUnwrap(result.audio.first { $0.source == "system" })
        XCTAssertEqual(system.gapsAt.count, 1, "\(system)")
        XCTAssertGreaterThan(system.silenceFrames, 40_000)
    }

    /// System audio that stops a little before the stop gets silence to the end of the video.
    /// That padding is no break of the source, so the report lists no gap.
    func testTheSilenceAtTheStopIsNoGap() async throws {
        var options = SyntheticCaptureSource.Options()
        options.systemAudioBreaks = [1.2...60]
        var settings = RecordingSettings()
        settings.microphone = false
        settings.meetingAudio = false
        let (recorder, _) = try makeRecorder(settings, options: options)
        try await recorder.start()
        try await Task.sleep(for: .seconds(1.5))
        let result = try await recorder.stop()
        let seconds = Double(result.durationMs) / 1000

        for index in [1, 2] {
            let s = try await samples(of: result.file, audioTrack: index)
            XCTAssertEqual(Double(s.count) / 48_000, seconds, accuracy: 0.1, "track \(index) length")
        }
        let system = try XCTUnwrap(result.audio.first { $0.source == "system" })
        XCTAssertGreaterThan(system.silenceFrames, 4_800, "the padding still counts as silence: \(system)")
        XCTAssertEqual(system.gapsAt, [], "\(system)")
    }

    /// The same click at the same host time in system audio and microphone
    /// must land at the same place in tracks 1, 2 and 3, read as a player
    /// reads them (edits applied). A real Mac showed system 0.5 s ahead.
    func testAClickLinesUpInEveryAudioTrack() async throws {
        var options = SyntheticCaptureSource.Options()
        options.clicks = [1.0, 2.0]
        let (recorder, _) = try makeRecorder(RecordingSettings(), options: options)
        try await recorder.start()
        try await Task.sleep(for: .seconds(3))
        let result = try await recorder.stop()

        var firstClick: [Int: Double] = [:]
        for index in [1, 2, 3] {
            let s = try await samples(of: result.file, audioTrack: index)
            let hit = try XCTUnwrap(s.firstIndex { abs($0) > 0.15 }, "track \(index) has no click")
            firstClick[index] = Double(hit) / 48_000
        }
        print("click at: \(firstClick), started \(result.startedHostMs), audio: \(result.audio)")
        let times = firstClick.values
        XCTAssertLessThan(times.max()! - times.min()!, 0.02, "\(firstClick)")
        // The source starts just before frame 0, so the click is near 1.0 s.
        XCTAssertEqual(firstClick[2]!, 1.0, accuracy: 0.25)
    }

    /// A busy Mac or build server sends 150 ms of system audio in one buffer. It must not
    /// move the sound that follows: the system track was 40 ms early.
    func testAClickLinesUpAfterOneLargeBuffer() async throws {
        var options = SyntheticCaptureSource.Options()
        options.clicks = [1.0]
        options.systemAudioStalls = [0.3...0.45]
        let (recorder, _) = try makeRecorder(RecordingSettings(), options: options)
        try await recorder.start()
        try await Task.sleep(for: .seconds(2))
        let result = try await recorder.stop()
        var click: [Int: Double] = [:]
        for index in [1, 2, 3] {
            let s = try await samples(of: result.file, audioTrack: index)
            click[index] = Double(try XCTUnwrap(s.firstIndex { abs($0) > 0.15 }, "track \(index) has no click")) / 48_000
        }
        XCTAssertLessThan(click.values.max()! - click.values.min()!, 0.02, "\(click), audio: \(result.audio)")
    }

    func testRawAudioMatchesTheTracks() async throws {
        var options = SyntheticCaptureSource.Options()
        options.clicks = [1.0]
        options.systemAudioBreaks = [0.4...0.8]
        let (recorder, _) = try makeRecorder(RecordingSettings(), options: options)
        try await recorder.start()
        try await Task.sleep(for: .seconds(2))
        let result = try await recorder.stop()

        XCTAssertEqual(result.rawAudio.map(\.lastPathComponent).sorted(), [
            result.file.deletingPathExtension().lastPathComponent + ".microphone.caf",
            result.file.deletingPathExtension().lastPathComponent + ".system.caf",
        ])
        let report = try Data(contentsOf: ScreenRecorder.reportURL(for: result.file))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: report) as? [String: Any])
        XCTAssertEqual(json["video_frames"] as? Int, result.videoFrames)
        XCTAssertNotNil(json["audio"] as? [[String: Any]])
        let expected = try await samples(of: result.file, audioTrack: 2).count
        for (index, source) in [(2, AudioTrack.Source.system), (3, .microphone)] {
            let url = RawAudioFiles.url(recording: result.file, source: source)
            XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "raw")
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.fileFormat.sampleRate, 48_000)
            XCTAssertEqual(file.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatLinearPCM)
            // Same length as the AAC track, within one AAC packet.
            XCTAssertEqual(Double(file.length), Double(expected), accuracy: 2048, "\(source)")
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                        frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let channel = try XCTUnwrap(buffer.floatChannelData)[0]
            let raw = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            let rawHit = try XCTUnwrap(raw.firstIndex { abs($0) > 0.15 }, "\(source) raw has no click")
            let aac = try await samples(of: result.file, audioTrack: index)
            let aacHit = try XCTUnwrap(aac.firstIndex { abs($0) > 0.15 }, "track \(index) has no click")
            XCTAssertLessThan(abs(Double(rawHit - aacHit)) / 48_000, 0.01, "\(source): \(rawHit) vs \(aacHit)")
        }
    }

    func testNoRawAudioWhenOff() async throws {
        var settings = RecordingSettings()
        settings.keepRawAudio = false
        let (recorder, _) = try makeRecorder(settings)
        try await recorder.start()
        try await Task.sleep(for: .seconds(1))
        let result = try await recorder.stop()
        XCTAssertTrue(result.rawAudio.isEmpty)
        let raw = result.file.deletingLastPathComponent().appendingPathComponent("raw")
        XCTAssertFalse(FileManager.default.fileExists(atPath: raw.path))
    }

    func testStartTwiceFails() async throws {
        let (recorder, _) = try makeRecorder()
        try await recorder.start()
        do {
            try await recorder.start()
            XCTFail("second start must fail")
        } catch let error as CaptureError {
            XCTAssertEqual(error, .alreadyRunning)
        }
        _ = try await recorder.stop()
        do {
            _ = try await recorder.stop()
            XCTFail("second stop must fail")
        } catch let error as CaptureError {
            XCTAssertEqual(error, .notRunning)
        }
    }
}

final class FrameProviderTests: XCTestCase {
    func testOneShotWhenNotRecording() async throws {
        let provider = CaptureFrameProvider(source: SyntheticCaptureSource(), maxLongEdge: 1280)
        let png = try await provider.currentFramePNG()
        XCTAssertEqual(ImageEncoding.pngSize(png), PixelSize(width: 1280, height: 720))
    }

    func testRecordedFrameWhileRecording() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-frames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = SyntheticCaptureSource()
        let recorder = ScreenRecorder(source: source) { started in
            root.appendingPathComponent(Recording.fileName(startedAt: .now()))
        }
        let provider = CaptureFrameProvider(source: source, recorder: recorder)
        try await recorder.start()
        XCTAssertTrue(recorder.isRecording)
        let t0 = MonotonicClock.nowMs()
        let png = try await provider.currentFramePNG()
        let elapsed = MonotonicClock.nowMs() - t0
        print("PNG of a 1920x1080 frame: \(png.count / 1024) KB in \(elapsed) ms")
        XCTAssertEqual(ImageEncoding.pngSize(png), PixelSize(width: 1920, height: 1080))
        _ = try await recorder.stop()
        XCTAssertFalse(recorder.isRecording)
        XCTAssertNil(recorder.currentFrame())
    }
}
