import AnnotateCore
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Records one capture source to a fragmented MP4.
///
/// - Track 1 (video): HEVC, or H.264 when no HEVC encoder exists.
/// - Audio track 1: system audio, AAC 48 kHz stereo. Speaker `others`.
/// - Audio track 2: microphone, AAC 48 kHz mono. Speaker `me`.
///
/// The file is fragmented: a killed process leaves a file that plays up to
/// the last fragment. The writer opens on the first video frame, and the
/// host time of that frame is the start of the recording. `FileProvider`
/// receives it, so that `SessionStore.recordingStarted(atMonotonicMs:)`
/// names the file with the UTC time of frame 0.
public final class ScreenRecorder: @unchecked Sendable {
    /// What the recorder knows when the first frame arrives.
    public struct Started: Sendable, Equatable {
        /// Host time of the first video frame, in ms. Same clock as `MonotonicClock`.
        public var hostMs: Int64
        public var size: PixelSize
        public var codec: VideoCodec
        public var audioTracks: [AudioTrack]
    }

    public struct Result: Sendable, Codable, Equatable {
        public var file: URL
        public var startedHostMs: Int64
        public var endedHostMs: Int64
        public var size: PixelSize
        public var codec: VideoCodec
        public var videoFrames: Int
        public var droppedVideoFrames: Int
        public var audio: [AudioTrackReport]
        public var bytes: Int64
        public var durationMs: Int64 { endedHostMs - startedHostMs }
    }

    /// Returns the file to write. Called once, on the recorder queue, at the
    /// first video frame.
    public typealias FileProvider = @Sendable (Started) throws -> URL

    private enum State { case idle, starting, recording, stopping, finished }

    public let source: CaptureSource
    public let settings: RecordingSettings
    private let fileProvider: FileProvider
    private let queue = DispatchQueue(label: "annotate.capture.recorder", qos: .userInitiated)

    // Confined to `queue`.
    private var state = State.idle
    private var codec = VideoCodec.hevc
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInputs: [MediaKind: AVAssetWriterInput] = [:]
    private var resamplers: [MediaKind: AudioResampler] = [:]
    private var size = PixelSize(width: 0, height: 0)
    private var startPts = CMTime.invalid
    private var lastVideoPts = CMTime.invalid
    private var videoFrames = 0
    private var droppedVideoFrames = 0
    private var failure: Error?
    private var firstFrameWaiter: CheckedContinuation<Void, Error>?

    // The newest frame, for `FrameProviding`. Guarded by `frameLock`.
    private let frameLock = NSLock()
    private var latestFrame: CVPixelBuffer?
    private var tapActive = false
    private var liveURL: URL?

    public init(source: CaptureSource, settings: RecordingSettings = .init(), fileProvider: @escaping FileProvider) {
        self.source = source
        self.settings = settings
        self.fileProvider = fileProvider
    }

    /// The order of audio tracks in the file.
    public static let audioKinds: [MediaKind] = [.systemAudio, .microphone]

    // MARK: Start

    /// Starts the source and returns when the first video frame is in the file.
    /// - Parameter timeout: seconds to wait for the first frame.
    public func start(timeout: Double = 5) async throws {
        let codec = try VideoEncoders.choose(from: settings.codecs)
        try queue.sync {
            guard state == .idle else { throw CaptureError.alreadyRunning }
            state = .starting
            self.codec = codec
        }
        do {
            _ = try await source.start(settings: settings) { [weak self] box, kind in
                guard let self else { return }
                self.queue.async { self.handle(box.buffer, kind) }
            }
            try await waitForFirstFrame(timeout: timeout)
        } catch {
            await source.stop()
            queue.sync {
                state = .finished
                writer?.cancelWriting()
            }
            throw error
        }
    }

    private func waitForFirstFrame(timeout: Double) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                if let failure = self.failure { return continuation.resume(throwing: failure) }
                if self.state == .recording { return continuation.resume() }
                self.firstFrameWaiter = continuation
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    guard let waiter = self.firstFrameWaiter else { return }
                    self.firstFrameWaiter = nil
                    waiter.resume(throwing: self.failure ?? CaptureError.noFrames)
                }
            }
        }
    }

    // MARK: Samples

    private func handle(_ sample: CMSampleBuffer, _ kind: MediaKind) {
        guard state == .starting || state == .recording, failure == nil else { return }
        switch kind {
        case .video: handleVideo(sample)
        case .systemAudio, .microphone: handleAudio(sample, kind)
        }
    }

    private func handleVideo(_ sample: CMSampleBuffer) {
        guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isValid else { return }
        if writer == nil {
            do {
                try openWriter(at: pts, size: PixelSize(width: CVPixelBufferGetWidth(pixels),
                                                        height: CVPixelBufferGetHeight(pixels)))
            } catch {
                return fail(error)
            }
        }
        setLatest(pixels)
        guard let input = videoInput, !lastVideoPts.isValid || pts > lastVideoPts else { return }
        guard input.isReadyForMoreMediaData else {
            droppedVideoFrames += 1
            return
        }
        guard input.append(sample) else { return fail(writerError("video append")) }
        videoFrames += 1
        lastVideoPts = pts
    }

    private func handleAudio(_ sample: CMSampleBuffer, _ kind: MediaKind) {
        guard state == .recording, let input = audioInputs[kind], let resampler = resamplers[kind] else { return }
        guard CMSampleBufferGetPresentationTimeStamp(sample) >= startPts else { return }
        do {
            guard let converted = try resampler.process(sample),
                  CMSampleBufferGetPresentationTimeStamp(converted) >= startPts else { return }
            guard input.isReadyForMoreMediaData else { return resampler.noteDropped() }
            guard input.append(converted) else { return fail(writerError("audio append")) }
            resampler.noteWritten(frames: CMSampleBufferGetNumSamples(converted))
        } catch {
            fail(error)
        }
    }

    private func openWriter(at pts: CMTime, size: PixelSize) throws {
        let started = Started(hostMs: HostTime.milliseconds(pts), size: size, codec: codec,
                              audioTracks: settings.audioTracks)
        let url = try fileProvider(started)
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = false
        writer.movieFragmentInterval = CMTime(seconds: settings.fragmentIntervalSeconds, preferredTimescale: 1000)

        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(size: size))
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw CaptureError.writer("cannot add a \(codec.rawValue) video track") }
        writer.add(video)

        var inputs: [MediaKind: AVAssetWriterInput] = [:]
        var resamplers: [MediaKind: AudioResampler] = [:]
        for (i, kind) in Self.audioKinds.enumerated() {
            let channels: AVAudioChannelCount = kind == .microphone ? 1 : 2
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings(channels: channels))
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CaptureError.writer("cannot add audio track \(i + 1)") }
            writer.add(input)
            inputs[kind] = input
            resamplers[kind] = AudioResampler(sampleRate: settings.audioSampleRate, channels: channels,
                                              report: AudioTrackReport(source: kind.rawValue, index: i + 1))
        }

        guard writer.startWriting() else {
            throw CaptureError.writer(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: pts)

        self.writer = writer
        self.videoInput = video
        self.audioInputs = inputs
        self.resamplers = resamplers
        self.size = size
        self.startPts = pts
        state = .recording
        frameLock.withLock {
            tapActive = true
            liveURL = url
        }
        if let waiter = firstFrameWaiter {
            firstFrameWaiter = nil
            waiter.resume()
        }
    }

    private func videoSettings(size: PixelSize) -> [String: Any] {
        [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: settings.bitRate(width: size.width, height: size.height, codec: codec),
                AVVideoExpectedSourceFrameRateKey: settings.framesPerSecond,
                AVVideoMaxKeyFrameIntervalKey: settings.framesPerSecond * 2,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ]
    }

    private func audioSettings(channels: AVAudioChannelCount) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: settings.audioSampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: max(64_000, settings.audioBitRate * Int(channels) / 2),
        ]
    }

    private func writerError(_ step: String) -> CaptureError {
        .writer("\(step): \(writer?.error?.localizedDescription ?? "status \(writer?.status.rawValue ?? -1)")")
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        frameLock.withLock { tapActive = false }
        if let waiter = firstFrameWaiter {
            firstFrameWaiter = nil
            waiter.resume(throwing: error)
        }
    }

    // MARK: Frame tap

    private func setLatest(_ pixels: CVPixelBuffer) {
        frameLock.withLock { latestFrame = pixels }
    }

    /// The newest video frame while a recording runs, else nil.
    public func currentFrame() -> CVPixelBuffer? {
        frameLock.withLock { tapActive ? latestFrame : nil }
    }

    /// The file being written, from the first frame on.
    public var liveFileURL: URL? { frameLock.withLock { liveURL } }

    /// True between the first frame and `stop`.
    public var isRecording: Bool { frameLock.withLock { tapActive } }

    // MARK: Stop

    /// Stops the source, closes the file and returns what was written.
    public func stop() async throws -> Result {
        let stopTime = HostTime.now()
        try queue.sync {
            guard state == .recording || state == .starting else { throw CaptureError.notRunning }
            state = .stopping
            frameLock.withLock { tapActive = false; latestFrame = nil }
        }
        await source.stop()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result, Error>) in
            queue.async { self.finish(at: stopTime, continuation) }
        }
    }

    private func finish(at stopTime: CMTime, _ continuation: CheckedContinuation<Result, Error>) {
        guard let writer, let videoInput else {
            state = .finished
            return continuation.resume(throwing: failure ?? CaptureError.noFrames)
        }
        if let failure {
            state = .finished
            writer.cancelWriting()
            return continuation.resume(throwing: failure)
        }
        let frame = CMTime(value: 1, timescale: CMTimeScale(settings.framesPerSecond))
        var end = stopTime
        if lastVideoPts.isValid, lastVideoPts + frame > end { end = lastVideoPts + frame }

        // Both audio tracks are always in the file, so track numbers never move.
        for kind in Self.audioKinds {
            guard let resampler = resamplers[kind], let input = audioInputs[kind],
                  resampler.report.frames == 0 else { continue }
            fillSilence(input, resampler, from: startPts, to: end)
        }

        videoInput.markAsFinished()
        audioInputs.values.forEach { $0.markAsFinished() }
        writer.endSession(atSourceTime: end)
        let endedHostMs = HostTime.milliseconds(end)
        writer.finishWriting {
            self.queue.async {
                self.state = .finished
                guard let writer = self.writer else { return continuation.resume(throwing: CaptureError.notRunning) }
                guard writer.status == .completed else {
                    return continuation.resume(throwing: CaptureError.writer(
                        writer.error?.localizedDescription ?? "finishWriting status \(writer.status.rawValue)"))
                }
                let bytes = (try? FileManager.default.attributesOfItem(atPath: writer.outputURL.path)[.size] as? NSNumber)?
                    .int64Value ?? 0
                continuation.resume(returning: Result(
                    file: writer.outputURL, startedHostMs: HostTime.milliseconds(self.startPts),
                    endedHostMs: endedHostMs, size: self.size, codec: self.codec,
                    videoFrames: self.videoFrames, droppedVideoFrames: self.droppedVideoFrames,
                    audio: Self.audioKinds.compactMap { self.resamplers[$0]?.report }, bytes: bytes))
            }
        }
    }

    private func fillSilence(_ input: AVAssetWriterInput, _ resampler: AudioResampler, from start: CMTime, to end: CMTime) {
        let rate = settings.audioSampleRate
        var position: Int64 = 0
        let total = Int64(CMTimeGetSeconds(end - start) * rate)
        while position < total {
            let count = AVAudioFrameCount(min(Int64(rate), total - position))
            let time = start + CMTime(value: position, timescale: CMTimeScale(rate))
            var waited = 0
            while !input.isReadyForMoreMediaData && waited < 200 {
                usleep(5_000)
                waited += 1
            }
            guard let buffer = try? resampler.silence(frames: count, at: time), input.append(buffer) else { return }
            resampler.noteWritten(frames: Int(count))
            position += Int64(count)
        }
        resampler.noteSilenceFilled()
    }
}
