#if canImport(AVFoundation)
import Accelerate
import AnnotateCore
import AVFoundation
import CoreMedia
import Foundation

/// `AudioExtracting` with AVFoundation.
///
/// Reads one audio track of a recording, mixes it to mono, resamples it to
/// 16 kHz and writes 32-bit float PCM to a CAF file. 16 kHz mono is the
/// native format of the speech model, so the analyzer does not convert again.
/// The file also reports where its first sample sits in the recording.
public struct AVAudioExtractor: AudioExtracting {
    public var sampleRate: Double
    /// Length of one frame of the level envelope.
    public var envelopeFrameMs: Int

    public init(sampleRate: Double = 16_000, envelopeFrameMs: Int = 20) {
        self.sampleRate = sampleRate
        self.envelopeFrameMs = envelopeFrameMs
    }

    public func extract(from media: URL, audioTrackIndex: Int, to output: URL) async throws -> ExtractedAudio {
        let asset = AVURLAsset(url: media)
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw TranscriptionError.unreadableAudio("\(media.lastPathComponent): \(error.localizedDescription)")
        }
        guard !tracks.isEmpty else { throw TranscriptionError.noAudioTracks(media.lastPathComponent) }
        guard (1...tracks.count).contains(audioTrackIndex) else {
            throw TranscriptionError.trackNotFound(file: media.lastPathComponent, index: audioTrackIndex)
        }
        return try read(asset: asset, track: tracks[audioTrackIndex - 1], to: output)
    }

    public func slice(_ audio: URL, from start: Double, to end: Double, output: URL) throws -> URL {
        let source = try AVAudioFile(forReading: audio)
        let rate = source.processingFormat.sampleRate
        let first = max(0, AVAudioFramePosition(start * rate))
        let last = min(source.length, AVAudioFramePosition((end * rate).rounded(.up)))
        guard last > first,
              let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat,
                                            frameCapacity: AVAudioFrameCount(last - first)) else {
            throw TranscriptionError.unreadableAudio("Empty range \(start)...\(end) s.")
        }
        source.framePosition = first
        try source.read(into: buffer, frameCount: AVAudioFrameCount(last - first))
        let out = try AVAudioFile(forWriting: output, settings: source.processingFormat.settings,
                                  commonFormat: source.processingFormat.commonFormat,
                                  interleaved: source.processingFormat.isInterleaved)
        try out.write(from: buffer)
        out.close()
        return output
    }

    private func read(asset: AVURLAsset, track: AVAssetTrack, to output: URL) throws -> ExtractedAudio {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw TranscriptionError.unreadableAudio(error.localizedDescription)
        }
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else {
            throw TranscriptionError.unreadableAudio("The audio track cannot be decoded.")
        }
        reader.add(readerOutput)
        guard reader.startReading() else {
            throw TranscriptionError.unreadableAudio(reader.error?.localizedDescription ?? "The reader did not start.")
        }

        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: 1, interleaved: false) else {
            throw TranscriptionError.unreadableAudio("No 16 kHz mono format.")
        }
        let file = try AVAudioFile(forWriting: output, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        var firstTime: CMTime?
        var frames: Int64 = 0
        var peak: Float = 0
        let frameSamples = Int(sampleRate * Double(envelopeFrameMs) / 1000)
        var envelope: [Float] = []
        var frameSum: Float = 0
        var frameCount = 0
        while let sample = readerOutput.copyNextSampleBuffer() {
            if firstTime == nil {
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                if pts.isNumeric { firstTime = pts }
            }
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                continue
            }
            buffer.frameLength = AVAudioFrameCount(count)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList)
            guard status == noErr else {
                reader.cancelReading()
                throw TranscriptionError.unreadableAudio("PCM copy failed with status \(status).")
            }
            if let channel = buffer.floatChannelData?[0] {
                var bufferPeak: Float = 0
                vDSP_maxmgv(channel, 1, &bufferPeak, vDSP_Length(count))
                peak = max(peak, bufferPeak)
                for i in 0..<count {
                    frameSum += channel[i] * channel[i]
                    frameCount += 1
                    if frameCount == frameSamples {
                        envelope.append((frameSum / Float(frameCount)).squareRoot())
                        frameSum = 0
                        frameCount = 0
                    }
                }
            }
            try file.write(from: buffer)
            frames += Int64(count)
        }
        if frameCount > 0 { envelope.append((frameSum / Float(frameCount)).squareRoot()) }
        file.close()
        if reader.status == .failed {
            throw TranscriptionError.unreadableAudio(reader.error?.localizedDescription ?? "Read failed.")
        }
        let startMs = firstTime.map { Int64(($0.seconds * 1000).rounded()) } ?? 0
        return ExtractedAudio(url: output, startOffsetMs: startMs,
                              durationMs: Int64((Double(frames) / sampleRate * 1000).rounded()), peak: peak,
                              envelope: envelope, envelopeFrameMs: envelopeFrameMs)
    }
}
#endif
