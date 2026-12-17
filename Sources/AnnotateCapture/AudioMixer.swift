import AVFoundation
import CoreMedia
import Foundation

/// Keeps samples inside full scale without hard clipping.
///
/// Below 0.8 a sample passes unchanged. Above it, the level bends smoothly
/// toward 1.0 and never reaches it, so the AAC encoder never clips. A real Mac
/// measured 278 clipped samples in the mix before this.
enum SoftLimiter {
    /// Samples below this pass unchanged.
    static let knee: Float = 0.7
    /// Output never exceeds this: -1.5 dBFS. AAC decoding overshoots peaks
    /// that sit near full scale; a real Mac measured system audio at 1.146
    /// after decode with a ceiling of 1.0. The headroom keeps the decoded
    /// track below full scale.
    static let ceiling: Float = 0.84

    @inline(__always)
    static func apply(_ x: Float) -> Float {
        let a = abs(x)
        guard a > knee else { return x }
        let bent = knee + (ceiling - knee) * tanh((a - knee) / (ceiling - knee))
        return x < 0 ? -bent : bent
    }

    /// Applies the limiter to every sample of a float, non-interleaved buffer.
    static func apply(to pcm: AVAudioPCMBuffer) {
        guard let data = pcm.floatChannelData else { return }
        for c in 0..<Int(pcm.format.channelCount) {
            for i in 0..<Int(pcm.frameLength) where abs(data[c][i]) > knee {
                data[c][i] = apply(data[c][i])
            }
        }
    }
}

/// Mixes system audio and microphone into one stereo track, live.
///
/// Track 1 of a recording is this mix. Browsers and the Drive preview play
/// only the first audio track, so it must hold both sides of the meeting.
///
/// Inputs are the 48 kHz float buffers of `AudioResampler`, timed on the host
/// clock. The mixer places each buffer at its sample position from the start
/// of the recording and emits a position once every source has passed it. A
/// source that falls more than `maxLagSeconds` behind (or never starts, as a
/// microphone without permission) no longer holds the mix back; its late
/// samples are dropped from the mix but stay in its own track.
final class AudioMixer {
    let format: AVAudioFormat
    let sources: Set<MediaKind>
    private let origin: CMTime
    private let maxLag: Int64
    private var emitted: Int64 = 0
    private var left: [Float] = []
    private var right: [Float] = []
    private var highWater: [MediaKind: Int64] = [:]
    private(set) var lateFrames: Int64 = 0

    init(origin: CMTime, sources: Set<MediaKind>, sampleRate: Double = 48_000, maxLagSeconds: Double = 0.3) {
        self.origin = origin
        self.sources = sources
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
        maxLag = Int64(maxLagSeconds * sampleRate)
    }

    private var rate: Double { format.sampleRate }

    /// Adds a converted buffer of one source.
    func add(_ sample: CMSampleBuffer, from kind: MediaKind) throws {
        guard sources.contains(kind), let pcm = try AudioBuffers.pcmBuffer(from: sample),
              let data = pcm.floatChannelData else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let position = Int64((CMTimeGetSeconds(pts - origin) * rate).rounded())
        let count = Int64(pcm.frameLength)
        let end = position + count
        highWater[kind] = max(highWater[kind] ?? 0, end)
        guard end > emitted else {
            lateFrames += count
            return
        }
        let skip = max(0, emitted - position)
        lateFrames += skip
        let needed = Int(end - emitted)
        if left.count < needed {
            left.append(contentsOf: repeatElement(0, count: needed - left.count))
            right.append(contentsOf: repeatElement(0, count: needed - right.count))
        }
        let channels = Int(pcm.format.channelCount)
        let l = data[0]
        let r = data[min(1, channels - 1)]
        var i = Int(skip)
        var j = Int(position + skip - emitted)
        while i < Int(count) {
            left[j] += l[i]
            right[j] += r[i]
            i += 1
            j += 1
        }
    }

    /// Mixed audio that is ready, as a sample buffer. Nil when nothing is ready.
    /// - Parameter final: emit everything, at stop.
    func drain(final: Bool = false) throws -> CMSampleBuffer? {
        guard let top = highWater.values.max() else { return nil }
        var target = top
        if !final {
            let slowest = sources.map { highWater[$0] ?? 0 }.min() ?? top
            target = max(slowest, top - maxLag)
        }
        guard target > emitted else { return nil }
        let count = Int(target - emitted)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let data = pcm.floatChannelData else { throw CaptureError.writer("cannot allocate a mix buffer") }
        pcm.frameLength = AVAudioFrameCount(count)
        let available = min(count, left.count)
        for i in 0..<count {
            data[0][i] = i < available ? SoftLimiter.apply(left[i]) : 0
            data[1][i] = i < available ? SoftLimiter.apply(right[i]) : 0
        }
        left.removeFirst(available)
        right.removeFirst(available)
        let pts = origin + CMTime(value: emitted, timescale: CMTimeScale(rate))
        emitted = target
        return try AudioBuffers.sampleBuffer(from: pcm, presentationTime: pts)
    }
}
