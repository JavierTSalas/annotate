import AVFoundation
import AnnotateCore
import Foundation

/// Lossless copies of each audio source, kept for the transcript.
///
/// Layout: `<session folder>/raw/<recording stem>.<source>.caf`, for example
/// `raw/recording_2026-12-17T04-49-00.120Z.system.caf`. Format: 48 kHz,
/// 32-bit float LPCM, channels as captured. Sample 0 is video frame 0, the
/// same time 0 as the MP4. Gaps hold silence. The files do not sync to Drive.
/// The transcriber deletes them when it has written the transcript.
public enum RawAudioFiles {
    public static let folderName = "raw"

    /// The path of one source's raw audio for a recording file.
    public static func url(recording: URL, source: AudioTrack.Source) -> URL {
        let stem = recording.deletingPathExtension().lastPathComponent
        return recording.deletingLastPathComponent()
            .appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent("\(stem).\(source.rawValue).caf")
    }
}

/// Writes one raw audio file. Confined to the recorder queue.
final class RawAudioWriter {
    let url: URL
    private var file: AVAudioFile?
    private let format: AVAudioFormat
    /// Frames written, silence included.
    private(set) var frames: Int64 = 0

    init(url: URL, sampleRate: Double, channels: AVAudioChannelCount) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: channels, interleaved: false) else {
            throw CaptureError.writer("raw audio format")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        self.url = url
        self.format = format
        self.file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                    interleaved: false)
    }

    /// Writes `pcm` so that its first frame lands at `position`. Pads a gap
    /// with silence and skips frames that are already written.
    func write(_ pcm: AVAudioPCMBuffer, at position: Int64) throws {
        guard file != nil else { return }
        try pad(to: position)
        let skip = frames - position
        guard skip < Int64(pcm.frameLength) else { return }
        var buffer = pcm
        if skip > 0 { buffer = try AudioBuffers.dropFirst(pcm, Int(skip)) }
        try file?.write(from: buffer)
        frames += Int64(buffer.frameLength)
    }

    /// Writes silence up to `position`.
    func pad(to position: Int64) throws {
        guard let file else { return }
        var left = position - frames
        while left > 0 {
            let count = AVAudioFrameCount(min(left, Int64(format.sampleRate)))
            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return }
            silence.frameLength = count
            if let channels = silence.floatChannelData {
                for c in 0..<Int(format.channelCount) { channels[c].update(repeating: 0, count: Int(count)) }
            }
            try file.write(from: silence)
            frames += Int64(count)
            left -= Int64(count)
        }
    }

    /// Closes the file. Later writes do nothing.
    func close() {
        file = nil
    }
}
