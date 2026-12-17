import AnnotateCore
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Records one capture source to a fragmented MP4.
///
/// - Video: HEVC, or H.264 when no HEVC encoder exists.
/// - Audio track 1: mix of system audio and microphone, AAC 48 kHz stereo,
///   for players that play only the first track.
/// - Audio track 2: system audio, stereo. Speaker `others`.
/// - Audio track 3: microphone, mono. Speaker `me`.
/// - Audio track 4 (optional): the meeting app alone, stereo. Speaker `others`.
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
        /// True when the file was rewritten with its index first after stop.
        public var optimized: Bool
        /// Lossless source audio for the transcript, in `raw/`. Empty when off.
        public var rawAudio: [URL] = []
        /// Problems found while recording, such as a silent system audio
        /// tap. The app can show them.
        public var warnings: [String] = []
        /// "tap", "screencapturekit" or "none"; nil for the synthetic source.
        public var systemAudioSource: String?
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
    private var audioTracks: [AudioWriterTrack] = []
    private var mixer: AudioMixer?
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
    private var startedInfo: Started?
    private var latestFrameHostMs: Int64 = 0

    public init(source: CaptureSource, settings: RecordingSettings = .init(), fileProvider: @escaping FileProvider) {
        self.source = source
        self.settings = settings
        self.fileProvider = fileProvider
    }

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
                // The frame tap updates here, not on the recorder queue: audio
                // and encoder back-pressure can hold that queue for hundreds of
                // ms, and a moment frame must show the screen as it is now.
                if kind == .video, let pixels = CMSampleBufferGetImageBuffer(box.buffer) {
                    let pts = CMSampleBufferGetPresentationTimeStamp(box.buffer)
                    if pts.isValid { self.setLatest(pixels, hostMs: HostTime.milliseconds(pts)) }
                }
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
        case .systemAudio, .microphone, .meetingAudio: handleAudio(sample, kind)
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
        guard state == .recording, let track = audioTracks.first(where: { $0.kind == kind }),
              let resampler = track.resampler else { return }
        guard CMSampleBufferGetPresentationTimeStamp(sample) >= startPts else { return }
        do {
            guard let converted = try resampler.process(sample),
                  CMSampleBufferGetPresentationTimeStamp(converted) >= startPts else { return }
            try appendOnTimeline(converted, to: track)
            if let mixer, mixer.sources.contains(kind) {
                try mixer.add(converted, from: kind)
                if let mixed = try mixer.drain(), let mixTrack = audioTracks.first(where: { $0.kind == nil }) {
                    try appendOnTimeline(mixed, to: mixTrack)
                }
            }
        } catch {
            fail(error)
        }
    }

    /// Appends a buffer at its own time, so that sample n of every audio track
    /// is `startPts + n / rate`.
    ///
    /// An AAC track has no holes: `AVAssetWriter` packs the samples one after
    /// the other and ignores a jump in the time stamps. So a break in the
    /// input (macOS sends no system audio while nothing plays) would pull all
    /// later audio earlier. This method writes silence into a break, and cuts
    /// samples that overlap audio already written. Each buffer is re-timed to
    /// the next sample of the track.
    private func appendOnTimeline(_ buffer: CMSampleBuffer, to track: AudioWriterTrack) throws {
        let rate = settings.audioSampleRate
        let position = Int64((CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer) - startPts) * rate).rounded())
        let count = Int64(CMSampleBufferGetNumSamples(buffer))
        let tolerance = Int64(rate * 0.005)
        var skip: Int64 = 0
        if position > track.report.frames + tolerance {
            insertSilence(track, frames: position - track.report.frames)
        } else if position < track.report.frames - tolerance {
            skip = track.report.frames - position
            guard skip < count else {
                track.report.overlapFrames += count
                return
            }
            track.report.overlapFrames += skip
        }
        guard let pcm = try AudioBuffers.pcmBuffer(from: buffer) else { return }
        // The raw copy gets the samples before the limiter, at the same
        // place as in the AAC track.
        try track.raw?.write(pcm, at: track.report.frames - skip)
        // Sources can exceed full scale (a real Mac measured 52 clipped
        // samples in system audio). Bend peaks below 1.0 before the encoder.
        SoftLimiter.apply(to: pcm)
        let time = startPts + CMTime(value: track.report.frames, timescale: CMTimeScale(rate))
        let retimed = try AudioBuffers.sampleBuffer(from: AudioBuffers.dropFirst(pcm, Int(skip)), presentationTime: time)
        if !track.input.isReadyForMoreMediaData { waitUntilReady(track.input, limit: 20) }
        _ = append(retimed, to: track)
    }

    /// Writes `frames` of silence at the end of a track. `asGap`: the source made a break here,
    /// so the report lists it. False for the padding at the stop, which is no break of the source.
    private func insertSilence(_ track: AudioWriterTrack, frames: Int64, asGap: Bool = true) {
        let rate = settings.audioSampleRate
        guard frames > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                                     channels: track.channels, interleaved: false) else { return }
        if asGap, frames >= Int64(rate * 0.1), track.report.gapsAt.count < 50 {
            track.report.gapsAt.append((Double(track.report.frames) / rate * 1000).rounded() / 1000)
        }
        var left = frames
        while left > 0 {
            let count = AVAudioFrameCount(min(Int64(rate), left))
            let time = startPts + CMTime(value: track.report.frames, timescale: CMTimeScale(rate))
            waitUntilReady(track.input)
            guard let buffer = try? AudioBuffers.silence(format: format, frames: count, at: time),
                  append(buffer, to: track) else { return }
            track.report.silenceFrames += Int64(count)
            left -= Int64(count)
        }
    }

    /// Appends to a track. Returns false when the buffer was dropped or failed.
    private func append(_ buffer: CMSampleBuffer, to track: AudioWriterTrack) -> Bool {
        guard track.input.isReadyForMoreMediaData else {
            track.report.dropped += 1
            return false
        }
        guard track.input.append(buffer) else {
            fail(writerError("audio append, track \(track.report.index)"))
            return false
        }
        track.report.frames += Int64(CMSampleBufferGetNumSamples(buffer))
        return true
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

        var tracks: [AudioWriterTrack] = []
        for track in settings.audioTracks {
            let kind = RecordingSettings.kind(for: track.source)
            let channels: AVAudioChannelCount = kind == .microphone ? 1 : 2
            let input = AVAssetWriterInput(mediaType: .audio,
                                           outputSettings: audioSettings(channels: channels, source: track.source))
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CaptureError.writer("cannot add audio track \(track.index)") }
            writer.add(input)
            let report = AudioTrackReport(source: track.source.rawValue, index: track.index)
            let resampler = kind.map { _ in
                AudioResampler(sampleRate: settings.audioSampleRate, channels: channels, report: report)
            }
            var raw: RawAudioWriter?
            if settings.keepRawAudio, kind != nil {
                raw = try RawAudioWriter(url: RawAudioFiles.url(recording: url, source: track.source),
                                         sampleRate: settings.audioSampleRate, channels: channels)
            }
            tracks.append(AudioWriterTrack(kind: kind, channels: channels, input: input, resampler: resampler,
                                           report: report, raw: raw))
        }
        var mixSources: Set<MediaKind> = []
        if settings.systemAudio { mixSources.insert(.systemAudio) }
        if settings.microphone { mixSources.insert(.microphone) }

        guard writer.startWriting() else {
            throw CaptureError.writer(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: pts)

        self.writer = writer
        self.videoInput = video
        self.audioTracks = tracks
        self.mixer = AudioMixer(origin: pts, sources: mixSources, sampleRate: settings.audioSampleRate)
        self.size = size
        self.startPts = pts
        state = .recording
        frameLock.withLock {
            tapActive = true
            liveURL = url
            startedInfo = started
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
                AVVideoMaxKeyFrameIntervalKey: max(1, Int(Double(settings.framesPerSecond) * settings.keyFrameIntervalSeconds)),
                AVVideoMaxKeyFrameIntervalDurationKey: settings.keyFrameIntervalSeconds,
                AVVideoAllowFrameReorderingKey: settings.allowFrameReordering,
            ] as [String: Any],
        ]
    }

    private func audioSettings(channels: AVAudioChannelCount, source: AudioTrack.Source) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: settings.audioSampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: max(32_000, settings.audioBitRate(for: source)),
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

    private func setLatest(_ pixels: CVPixelBuffer, hostMs: Int64) {
        frameLock.withLock {
            guard hostMs >= latestFrameHostMs || latestFrame == nil else { return }
            latestFrame = pixels
            latestFrameHostMs = hostMs
        }
    }

    /// What the recorder knew at the first frame. Nil before it.
    public var started: Started? { frameLock.withLock { startedInfo } }

    /// The newest video frame and its host time in ms, while a recording runs.
    public func currentFrameWithTime() -> (frame: CVPixelBuffer, hostMs: Int64)? {
        frameLock.withLock { tapActive ? latestFrame.map { ($0, latestFrameHostMs) } : nil }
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
        var result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result, Error>) in
            queue.async { self.finish(at: stopTime, continuation) }
        }
        result.warnings = source.warnings
        result.systemAudioSource = source.systemAudioRoute
        if settings.optimizeAfterStop {
            // A failure keeps the fragmented file, which still plays.
            if (try? await Remuxer.optimizeForPlayback(result.file)) != nil {
                result.optimized = true
                result.bytes = (try? FileManager.default.attributesOfItem(atPath: result.file.path)[.size] as? NSNumber)?
                    .int64Value ?? result.bytes
            }
        }
        // Keep the counters beside the video, so an app recording can be
        // judged later: frames, drops, gaps, drift, optimized.
        if let data = try? Self.reportEncoder.encode(result) {
            try? data.write(to: Self.reportURL(for: result.file), options: .atomic)
        }
        return result
    }

    /// `<recording stem>.capture.json` beside the recording.
    public static func reportURL(for recording: URL) -> URL {
        recording.deletingPathExtension().appendingPathExtension("capture.json")
    }

    private static var reportEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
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

        if let mixer, let mixTrack = audioTracks.first(where: { $0.kind == nil }),
           let rest = try? mixer.drain(final: true) {
            try? appendOnTimeline(rest, to: mixTrack)
        }
        // Every listed track is in the file and runs to the end, so track
        // numbers never move and every track has the length of the video.
        let total = Int64((CMTimeGetSeconds(end - startPts) * settings.audioSampleRate).rounded())
        for track in audioTracks {
            if track.report.frames == 0 { track.report.silenceFilled = true }
            insertSilence(track, frames: total - track.report.frames, asGap: false)
            try? track.raw?.pad(to: total)
            track.raw?.close()
        }

        videoInput.markAsFinished()
        audioTracks.forEach { $0.input.markAsFinished() }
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
                    audio: self.audioTracks.map(\.report), bytes: bytes, optimized: false,
                    rawAudio: self.audioTracks.compactMap { $0.raw?.url }))
            }
        }
    }

    private func waitUntilReady(_ input: AVAssetWriterInput, limit: Int = 200) {
        var waited = 0
        while !input.isReadyForMoreMediaData && waited < limit {
            usleep(5_000)
            waited += 1
        }
    }
}

/// One audio track of the file being written. Confined to the recorder queue.
private final class AudioWriterTrack {
    /// The source. Nil for the mix.
    let kind: MediaKind?
    let channels: AVAudioChannelCount
    let input: AVAssetWriterInput
    let resampler: AudioResampler?
    /// The lossless copy for the transcript. Nil for the mix, or when off.
    let raw: RawAudioWriter?
    private var ownReport: AudioTrackReport

    init(kind: MediaKind?, channels: AVAudioChannelCount, input: AVAssetWriterInput, resampler: AudioResampler?,
         report: AudioTrackReport, raw: RawAudioWriter?) {
        self.kind = kind
        self.raw = raw
        self.channels = channels
        self.input = input
        self.resampler = resampler
        self.ownReport = report
    }

    /// The resampler's input statistics, with the writer's counts.
    var report: AudioTrackReport {
        get {
            guard var r = resampler?.report else { return ownReport }
            r.frames = ownReport.frames
            r.dropped = ownReport.dropped
            r.silenceFilled = ownReport.silenceFilled
            r.silenceFrames = ownReport.silenceFrames
            r.overlapFrames = ownReport.overlapFrames
            r.gapsAt = ownReport.gapsAt
            return r
        }
        set { ownReport = newValue }
    }
}
