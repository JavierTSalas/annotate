import AVFoundation
import CoreMedia
import Foundation

/// What happened to one audio track during a recording. Spike 3 reads it.
public struct AudioTrackReport: Sendable, Codable, Equatable {
    public var source: String
    public var index: Int
    /// Frames written to the file, at the output rate.
    public var frames: Int64 = 0
    /// Every input sample rate seen. AirPods switch rate when the
    /// microphone opens.
    public var inputSampleRates: [Int] = []
    public var formatChanges: Int = 0
    /// Breaks in the input timeline longer than 100 ms. Each one re-anchors
    /// the track to the host clock.
    public var gaps: Int = 0
    /// Largest difference between the sample count and the host clock, in
    /// milliseconds, between two anchors.
    public var maxDriftMs: Double = 0
    /// Buffers that the writer was not ready for.
    public var dropped: Int = 0
    /// True when the source delivered nothing and the track holds silence.
    public var silenceFilled: Bool = false
    /// Frames of silence written into breaks and at the end, so the track
    /// keeps the timeline of the video.
    public var silenceFrames: Int64 = 0
    /// Frames cut because they overlapped audio already written.
    public var overlapFrames: Int64 = 0
    /// Times the input clock drifted more than `AudioResampler.maxDriftMs`
    /// from the sample count and the timeline was re-anchored to it.
    public var driftResets: Int = 0
    /// Seconds from the start of the recording of each break of the source of
    /// 100 ms or more that was filled with silence. At most 50. The padding
    /// from the last audio to the end of the video is not a break.
    public var gapsAt: [Double] = []

    public init(source: String, index: Int) {
        self.source = source
        self.index = index
    }
}

/// Converts audio buffers of any PCM format to one fixed format:
/// 32-bit float, non-interleaved, at the output sample rate.
///
/// Output times are sample-accurate from an anchor on the host clock. A
/// format change or a break in the input moves the anchor.
final class AudioResampler {
    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var anchor = CMTime.invalid
    private var framesOut: Int64 = 0
    private var framesIn: Int64 = 0
    private var expectedNextInput = CMTime.invalid
    private(set) var report: AudioTrackReport

    init(sampleRate: Double, channels: AVAudioChannelCount, report: AudioTrackReport) {
        outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                     channels: channels, interleaved: false)!
        self.report = report
    }

    /// Drift between input time stamps and the sample count that triggers a
    /// re-anchor, in ms.
    static let maxDriftMs = 20.0

    private var outputTimescale: CMTimeScale { CMTimeScale(outputFormat.sampleRate) }

    /// Converts one buffer. Returns nil when the converter holds the samples
    /// back for now.
    func process(_ sampleBuffer: CMSampleBuffer) throws -> CMSampleBuffer? {
        guard let input = try AudioBuffers.pcmBuffer(from: sampleBuffer) else { return nil }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let rate = input.format.sampleRate

        if let current = inputFormat, current == input.format {
            if expectedNextInput.isValid, abs(CMTimeGetSeconds(pts - expectedNextInput)) > 0.1 {
                report.gaps += 1
                reanchor()
            }
        } else {
            if inputFormat != nil { report.formatChanges += 1 }
            inputFormat = input.format
            converter = AVAudioConverter(from: input.format, to: outputFormat)
            reanchor()
        }
        if !report.inputSampleRates.contains(Int(rate)) { report.inputSampleRates.append(Int(rate)) }
        guard let converter else { throw CaptureError.writer("no converter from \(input.format) to \(outputFormat)") }

        if !anchor.isValid {
            anchor = pts
            framesOut = 0
            framesIn = 0
        } else {
            let expected = anchor + CMTime(value: framesIn, timescale: CMTimeScale(rate))
            let drift = abs(CMTimeGetSeconds(pts - expected)) * 1000
            report.maxDriftMs = max(report.maxDriftMs, drift)
            // Output times count samples from the anchor. A device whose
            // sample clock runs off the host clock (a Core Audio tap showed
            // 66 ms on a real Mac) would move audio away from the video, so
            // follow the host clock again. The recorder fills or cuts the
            // difference on the timeline.
            if drift > Self.maxDriftMs {
                report.driftResets += 1
                converter.reset()
                anchor = pts
                framesOut = 0
                framesIn = 0
            }
        }
        framesIn += Int64(input.frameLength)
        expectedNextInput = pts + CMTime(value: CMTimeValue(input.frameLength), timescale: CMTimeScale(rate))

        let capacity = AVAudioFrameCount(Double(input.frameLength) * outputFormat.sampleRate / rate) + 256
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw CaptureError.writer("cannot allocate an audio buffer")
        }
        let feed = InputFeed(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { wanted, inputStatus in
            feed.next(wanted, inputStatus)
        }
        if status == .error { throw CaptureError.writer("audio conversion: \(error?.localizedDescription ?? "unknown")") }
        guard output.frameLength > 0 else { return nil }

        let outPts = anchor + CMTime(value: framesOut, timescale: outputTimescale)
        framesOut += Int64(output.frameLength)
        return try AudioBuffers.sampleBuffer(from: output, presentationTime: outPts)
    }

    /// A silent buffer in the output format.
    func silence(frames: AVAudioFrameCount, at time: CMTime) throws -> CMSampleBuffer {
        try AudioBuffers.silence(format: outputFormat, frames: frames, at: time)
    }

    private func reanchor() {
        converter?.reset()
        anchor = .invalid
        expectedNextInput = .invalid
    }
}

/// Gives one buffer to an `AVAudioConverter` input block, then says
/// "no data now" so the converter keeps its state for the next call.
///
/// It never gives more frames than the converter asks for (at most 4096). The
/// converter keeps what is over, fills its next outputs from that and does not
/// ask for input then, so the next buffers were lost. One buffer of 150 ms made
/// all later audio 40 ms early.
private final class InputFeed: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private var given: AVAudioFrameCount = 0
    /// The converter reads it after the block returns.
    private var part: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }

    func next(_ wanted: AVAudioPacketCount,
              _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        let count = min(max(wanted, 1), buffer.frameLength - given)
        guard count > 0 else {
            status.pointee = .noDataNow
            return nil
        }
        part = count == buffer.frameLength ? buffer : AudioBuffers.slice(buffer, from: given, frames: count)
        guard let part else {
            status.pointee = .noDataNow
            return nil
        }
        given += count
        status.pointee = .haveData
        return part
    }
}

/// Conversions between Core Media and AVFAudio buffers.
public enum AudioBuffers {
    /// A copy of a float, non-interleaved buffer without its first `count` frames.
    public static func dropFirst(_ pcm: AVAudioPCMBuffer, _ count: Int) throws -> AVAudioPCMBuffer {
        guard count > 0 else { return pcm }
        let left = max(0, Int(pcm.frameLength) - count)
        guard let out = AVAudioPCMBuffer(pcmFormat: pcm.format, frameCapacity: AVAudioFrameCount(max(1, left))),
              let src = pcm.floatChannelData, let dst = out.floatChannelData else {
            throw CaptureError.writer("cannot slice an audio buffer")
        }
        out.frameLength = AVAudioFrameCount(left)
        for c in 0..<Int(pcm.format.channelCount) {
            dst[c].update(from: src[c].advanced(by: count), count: left)
        }
        return out
    }

    /// A copy of `frames` frames of a PCM buffer of any format.
    static func slice(_ pcm: AVAudioPCMBuffer, from start: AVAudioFrameCount, frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard start + frames <= pcm.frameLength,
              let out = AVAudioPCMBuffer(pcmFormat: pcm.format, frameCapacity: frames) else { return nil }
        out.frameLength = frames
        let bytesPerFrame = Int(pcm.format.streamDescription.pointee.mBytesPerFrame)
        let source = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        for (from, to) in zip(source, UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)) {
            guard let from = from.mData, let to = to.mData else { return nil }
            memcpy(to, from + Int(start) * bytesPerFrame, Int(frames) * bytesPerFrame)
        }
        return out
    }

    /// A silent buffer of a float, non-interleaved format.
    public static func silence(format: AVAudioFormat, frames: AVAudioFrameCount, at time: CMTime) throws -> CMSampleBuffer {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw CaptureError.writer("cannot allocate an audio buffer")
        }
        buffer.frameLength = frames
        if let channels = buffer.floatChannelData {
            for c in 0..<Int(format.channelCount) {
                channels[c].update(repeating: 0, count: Int(frames))
            }
        }
        return try sampleBuffer(from: buffer, presentationTime: time)
    }

    /// Copies the PCM samples of a sample buffer into an `AVAudioPCMBuffer`.
    public static func pcmBuffer(from sampleBuffer: CMSampleBuffer) throws -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        pcm.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList)
        guard status == noErr else { throw CaptureError.writer("cannot read audio samples (\(status))") }
        return pcm
    }

    /// Wraps an `AVAudioPCMBuffer` in a sample buffer at a presentation time.
    public static func sampleBuffer(from pcm: AVAudioPCMBuffer, presentationTime: CMTime) throws -> CMSampleBuffer {
        var formatDescription: CMAudioFormatDescription?
        var status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: pcm.format.streamDescription,
            layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &formatDescription)
        guard status == noErr, let formatDescription else {
            throw CaptureError.writer("cannot describe the audio format (\(status))")
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(pcm.format.sampleRate)),
            presentationTimeStamp: presentationTime, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: formatDescription,
            sampleCount: CMItemCount(pcm.frameLength), sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer)
        guard status == noErr, let sampleBuffer else {
            throw CaptureError.writer("cannot make an audio sample buffer (\(status))")
        }
        status = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer, blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0,
            bufferList: pcm.audioBufferList)
        guard status == noErr else { throw CaptureError.writer("cannot fill an audio sample buffer (\(status))") }
        return sampleBuffer
    }
}
