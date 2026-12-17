import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// A capture source that needs no screen and no permission.
///
/// Video: a color that changes each second and a white bar that moves one
/// step per frame. Audio: a 440 Hz tone as system audio, an 880 Hz tone as
/// microphone and a 660 Hz tone as meeting app. The audio rates differ from 48 kHz on purpose, to exercise
/// the resampler: 44.1 kHz stereo and 24 kHz mono (the AirPods rate).
public final class SyntheticCaptureSource: CaptureSource, @unchecked Sendable {
    public struct Options: Sendable, Equatable {
        public var width = 1920
        public var height = 1080
        public var systemSampleRate = 44_100.0
        public var microphoneSampleRate = 24_000.0
        /// Audio buffer length in seconds.
        public var audioChunk = 0.02
        /// Seconds from the start during which system audio sends nothing,
        /// as macOS does while nothing plays.
        public var systemAudioBreaks: [ClosedRange<Double>] = []
        /// Seconds from the start during which system audio waits. The samples are not lost:
        /// they come after it in one large buffer, as from a Mac that was busy.
        public var systemAudioStalls: [ClosedRange<Double>] = []
        /// Seconds from the start of 5 ms clicks on every audio source at the
        /// same host time. When set, the sources send silence between clicks
        /// instead of tones. Used to check that tracks line up.
        public var clicks: [Double] = []
        public init() {}
    }

    public let name = "synthetic"
    public let options: Options
    private let queue = DispatchQueue(label: "annotate.capture.synthetic", qos: .userInitiated)

    // Confined to `queue`.
    private var timers: [DispatchSourceTimer] = []
    private var handler: (@Sendable (SampleBox, MediaKind) -> Void)?
    private var pool: CVPixelBufferPool?
    private var formatDescription: CMVideoFormatDescription?
    private var size = PixelSize(width: 0, height: 0)
    private var frameIndex = 0
    private var audioClock: [MediaKind: (start: CMTime, written: Int64)] = [:]

    public init(options: Options = .init()) {
        self.options = options
    }

    public func start(settings: RecordingSettings,
                      handler: @escaping @Sendable (SampleBox, MediaKind) -> Void) async throws -> PixelSize {
        try queue.sync {
            guard self.handler == nil else { throw CaptureError.alreadyRunning }
            let capped = VideoSize.capped(width: options.width, height: options.height,
                                          maxLongEdge: settings.maxLongEdge)
            size = PixelSize(width: capped.width, height: capped.height)
            pool = try Self.makePool(size)
            formatDescription = nil
            frameIndex = 0
            self.handler = handler
            let now = HostTime.now()
            audioClock = [:]

            let video = DispatchSource.makeTimerSource(queue: queue)
            let interval = 1.0 / Double(settings.framesPerSecond)
            video.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(2))
            video.setEventHandler { [weak self] in self?.emitFrame() }
            timers.append(video)

            var audio: [(MediaKind, Double, Int)] = []
            if settings.systemAudio { audio.append((.systemAudio, options.systemSampleRate, 2)) }
            if settings.microphone { audio.append((.microphone, options.microphoneSampleRate, 1)) }
            if settings.meetingAudio { audio.append((.meetingAudio, 48_000, 2)) }
            for (kind, rate, channels) in audio {
                audioClock[kind] = (now, 0)
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(), repeating: options.audioChunk, leeway: .milliseconds(2))
                let frequency = kind == .microphone ? 880.0 : kind == .meetingAudio ? 660.0 : 440.0
                timer.setEventHandler { [weak self] in
                    self?.emitAudio(kind, rate: rate, channels: AVAudioChannelCount(channels), frequency: frequency)
                }
                timers.append(timer)
            }
            timers.forEach { $0.resume() }
        }
        return size
    }

    public func stop() async {
        queue.sync {
            timers.forEach { $0.cancel() }
            timers = []
            handler = nil
        }
    }

    public func snapshot(maxLongEdge: Int) async throws -> CGImage {
        let image = try queue.sync { () throws -> CGImage in
            let capped = VideoSize.capped(width: options.width, height: options.height, maxLongEdge: maxLongEdge)
            let size = PixelSize(width: capped.width, height: capped.height)
            let pool = try Self.makePool(size)
            let pixels = try Self.render(pool: pool, size: size, index: frameIndex)
            return try ImageEncoding.cgImage(from: pixels)
        }
        return image
    }

    // MARK: Video

    private func emitFrame() {
        guard let handler, let pool else { return }
        do {
            let pixels = try Self.render(pool: pool, size: size, index: frameIndex)
            frameIndex += 1
            if formatDescription == nil {
                CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels,
                                                             formatDescriptionOut: &formatDescription)
            }
            guard let formatDescription else { return }
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: HostTime.now(),
                                            decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels,
                                                     formatDescription: formatDescription,
                                                     sampleTiming: &timing, sampleBufferOut: &sample)
            if let sample { handler(SampleBox(sample), .video) }
        } catch {
            return
        }
    }

    static func makePool(_ size: PixelSize) throws -> CVPixelBufferPool {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width,
            kCVPixelBufferHeightKey as String: size.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else { throw CaptureError.image("pixel buffer pool (\(status))") }
        return pool
    }

    /// Draws frame `index`: a background color that changes each second and a
    /// 16 px white bar that moves 8 px per frame.
    static func render(pool: CVPixelBufferPool, size: PixelSize, index: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw CaptureError.image("pixel buffer (\(status))") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw CaptureError.image("no base address") }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let palette: [UInt32] = [0xFF20_2A44, 0xFF44_2A20, 0xFF2A_4420, 0xFF40_2050]  // BGRA, little-endian ARGB
        var background = palette[(index / 30) % palette.count]
        var white: UInt32 = 0xFFFF_FFFF
        let barX = (index * 8) % max(1, size.width - 16)
        for y in 0..<size.height {
            let row = base.advanced(by: y * rowBytes)
            memset_pattern4(row, &background, size.width * 4)
            memset_pattern4(row.advanced(by: barX * 4), &white, 16 * 4)
        }
        return buffer
    }

    // MARK: Audio

    private func emitAudio(_ kind: MediaKind, rate: Double, channels: AVAudioChannelCount, frequency: Double) {
        guard let handler, let clock = audioClock[kind] else { return }
        let elapsed = CMTimeGetSeconds(HostTime.now() - clock.start)
        if kind == .systemAudio, options.systemAudioStalls.contains(where: { $0.contains(elapsed) }) { return }
        // Write every sample due by now, so the tone is gap-free whatever the
        // timer jitter is.
        let due = Int64(elapsed * rate)
        let count = due - clock.written
        guard count > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                         channels: channels, interleaved: false),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let data = pcm.floatChannelData else { return }
        let startSeconds = Double(clock.written) / rate
        if kind == .systemAudio, options.systemAudioBreaks.contains(where: { $0.contains(startSeconds) }) {
            audioClock[kind] = (clock.start, due)
            return
        }
        pcm.frameLength = AVAudioFrameCount(count)
        for i in 0..<Int(count) {
            let t = Double(clock.written + Int64(i)) / rate
            var value = Float(0.2 * sin(2 * .pi * frequency * t))
            if !options.clicks.isEmpty {
                value = options.clicks.contains { t >= $0 && t < $0 + 0.005 } ? 0.5 : 0
            }
            for c in 0..<Int(channels) { data[c][i] = value }
        }
        let pts = clock.start + CMTime(value: clock.written, timescale: CMTimeScale(rate))
        audioClock[kind] = (clock.start, due)
        if let sample = try? AudioBuffers.sampleBuffer(from: pcm, presentationTime: pts) {
            handler(SampleBox(sample), kind)
        }
    }
}
