import AnnotateCore
import AVFoundation
import CoreMedia
import Foundation

/// Rewrites the audio of a finished recording with `AudioPolish`, and copies
/// the video as it is.
///
/// Sources, best first: the lossless sidecars in `raw/` (right after a
/// recording, before the transcriber deletes them), else the AAC tracks of
/// the file itself. Every track keeps its sample count and its start, so the
/// file has the same length and every time in the session still points at
/// the same word. The mix (track 1) is made again from the polished system
/// audio and microphone.
///
/// `<stem>.polish.json` beside the recording says what was done. A file that
/// has one is not polished twice.
public enum RecordingPolish {
    /// Raised when the chain changes, so older polishes can be told apart.
    public static let version = 1
    static let sampleRate = 48_000.0

    public struct TrackReport: Sendable, Codable, Equatable {
        public var index: Int
        public var source: String
        public var silent: Bool
        public var lufsBefore: Double?
        public var lufsAfter: Double?
        public var frames: Int64
    }

    public struct Report: Sendable, Codable, Equatable {
        public var version: Int
        /// "raw" when the lossless sidecars were read, "recording" for the AAC tracks.
        public var input: String
        public var tracks: [TrackReport]
        public var durationBeforeMs: Int64
        public var durationAfterMs: Int64
        public var elapsedMs: Int64
        public var backup: String?
        public var polishedAt: String
    }

    public static func reportURL(for recording: URL) -> URL {
        recording.deletingPathExtension().appendingPathExtension("polish.json")
    }

    public static func isPolished(_ recording: URL) -> Bool {
        FileManager.default.fileExists(atPath: reportURL(for: recording).path)
    }

    /// Polishes one recording in place.
    ///
    /// - Parameters:
    ///   - tracks: the audio tracks as the session lists them. Empty: read the
    ///     layout from the file (mix, system, microphone, meeting).
    ///   - backupFolder: when set, the original is copied there first, and
    ///     nothing changes if the copy fails.
    ///   - force: polish again when a report says it was done.
    @discardableResult
    public static func polish(recording: URL, tracks: [AudioTrack] = [], backupFolder: URL? = nil,
                              force: Bool = false) async throws -> Report {
        let started = Date()
        if !force, isPolished(recording) { throw CaptureError.writer("\(recording.lastPathComponent) is polished already") }
        let asset = AVURLAsset(url: recording)
        let assetTracks = try await asset.load(.tracks).sorted { $0.trackID < $1.trackID }
        let audioAssetTracks = assetTracks.filter { $0.mediaType == .audio }
        guard !audioAssetTracks.isEmpty else { throw CaptureError.writer("\(recording.lastPathComponent) has no audio") }
        let layout = tracks.isEmpty ? defaultLayout(count: audioAssetTracks.count) : tracks.sorted { $0.index < $1.index }
        guard layout.count == audioAssetTracks.count else {
            throw CaptureError.writer("\(recording.lastPathComponent): \(audioAssetTracks.count) audio tracks, the session lists \(layout.count)")
        }
        let durationBefore = try await asset.load(.duration)

        // Where each source comes from.
        var inputs: [AudioTrack.Source: TrackInput] = [:]
        var usedRaw = false
        for (track, assetTrack) in zip(layout, audioAssetTracks) where track.source != .mix {
            let raw = RawAudioFiles.url(recording: recording, source: track.source)
            let channels = try await channelCount(of: assetTrack)
            if FileManager.default.fileExists(atPath: raw.path), let file = try? AVAudioFile(forReading: raw),
               file.processingFormat.sampleRate == sampleRate {
                inputs[track.source] = .raw(raw, channels: Int(file.processingFormat.channelCount))
                usedRaw = true
            } else {
                inputs[track.source] = .track(recording, trackID: assetTrack.trackID, channels: channels)
            }
        }
        // A recording that has only a mix (very old ones) polishes the mix as the voice.
        if inputs.isEmpty, let first = audioAssetTracks.first {
            inputs[.mix] = .track(recording, trackID: first.trackID, channels: try await channelCount(of: first))
        }

        // Pass 1: analysis of every source.
        var analyses: [AudioTrack.Source: PolishAnalysis] = [:]
        try await withThrowingTaskGroup(of: (AudioTrack.Source, PolishAnalysis).self) { group in
            for (source, input) in inputs {
                group.addTask {
                    let settings = source == .mix ? AudioPolishSettings.microphone : AudioPolishSettings.for(source)
                    let reader = try await input.open()
                    let analyzer = PolishAnalyzer(channels: reader.channels, sampleRate: sampleRate, settings: settings)
                    while let block = try reader.read() { analyzer.add(block) }
                    return (source, analyzer.finish())
                }
            }
            for try await (source, analysis) in group { analyses[source] = analysis }
        }

        // Pass 2: write a new file. Video is copied, audio is encoded again.
        let folder = recording.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".\(recording.deletingPathExtension().lastPathComponent).polish-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: temp) }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        var pumps: [Pump] = []
        var reports: [TrackReport] = []
        var audioPosition = 0
        for assetTrack in assetTracks {
            if assetTrack.mediaType == .audio {
                let track = layout[audioPosition]
                audioPosition += 1
                let channels = try await channelCount(of: assetTrack)
                let range = try await assetTrack.load(.timeRange)
                let targetFrames = Int64((range.end.seconds * sampleRate).rounded())
                let chains: [(PolishChain, Float)]
                var report = TrackReport(index: track.index, source: track.source.rawValue, silent: true, frames: 0)
                if track.source == .mix && inputs[.mix] == nil {
                    // The mix of the polished system audio and microphone.
                    var parts: [(PolishChain, Float)] = []
                    for source in [AudioTrack.Source.system, .microphone] {
                        guard let input = inputs[source], let analysis = analyses[source] else { continue }
                        let chain = PolishChain(reader: try await input.open(), sampleRate: sampleRate,
                                                settings: .for(source), analysis: analysis)
                        parts.append((chain, 1))
                        if !analysis.isSilent { report.silent = false }
                    }
                    chains = parts
                } else {
                    let source = inputs[track.source] != nil ? track.source : .mix
                    guard let input = inputs[source], let analysis = analyses[source] else {
                        throw CaptureError.writer("no input for the \(track.source.rawValue) track")
                    }
                    let settings = source == .mix ? AudioPolishSettings.microphone : AudioPolishSettings.for(source)
                    let chain = PolishChain(reader: try await input.open(), sampleRate: sampleRate,
                                            settings: settings, analysis: analysis)
                    report.silent = analysis.isSilent
                    report.lufsBefore = analysis.isSilent ? nil : rounded(chain.plannedGain.lufsBefore)
                    report.lufsAfter = analysis.isSilent ? nil : rounded(chain.plannedGain.lufsAfter)
                    chains = [(chain, 1)]
                }
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings(channels: channels))
                input.expectsMediaDataInRealTime = false
                guard writer.canAdd(input) else { throw CaptureError.writer("cannot add audio track \(track.index)") }
                writer.add(input)
                let pump = AudioPump(chains: chains, channels: channels, input: input, targetFrames: targetFrames,
                                     ceiling: AudioPolishSettings.microphone.ceiling, label: "\(track.index)")
                pumps.append(pump)
                reports.append(report)
            } else {
                let (descriptions, transform, timeScale) = try await assetTrack.load(.formatDescriptions, .preferredTransform,
                                                                                    .naturalTimeScale)
                let output = AVAssetReaderTrackOutput(track: assetTrack, outputSettings: nil)
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else { throw CaptureError.writer("cannot read track \(assetTrack.trackID)") }
                reader.add(output)
                let input = AVAssetWriterInput(mediaType: assetTrack.mediaType, outputSettings: nil,
                                               sourceFormatHint: descriptions.first)
                input.expectsMediaDataInRealTime = false
                if assetTrack.mediaType == .video {
                    input.transform = transform
                    if timeScale > 0 { input.mediaTimeScale = timeScale }
                }
                guard writer.canAdd(input) else { throw CaptureError.writer("cannot write track \(assetTrack.trackID)") }
                writer.add(input)
                pumps.append(CopyPump(TrackPump(reader: reader, output: output, input: input, trackID: assetTrack.trackID)))
            }
        }

        guard reader.startReading() else { throw reader.error ?? CaptureError.writer("cannot read \(recording.lastPathComponent)") }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw writer.error ?? CaptureError.writer("cannot write the polished recording")
        }
        writer.startSession(atSourceTime: .zero)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for pump in pumps {
                group.enter()
                pump.start { group.leave() }
            }
            group.notify(queue: .global()) { continuation.resume() }
        }
        if let failure = pumps.compactMap(\.failure).first ?? (reader.status == .failed ? reader.error.map { "\($0)" } : nil) {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw CaptureError.writer(failure)
        }
        writer.endSession(atSourceTime: durationBefore)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? CaptureError.writer("cannot finish the polished recording")
        }
        for (i, pump) in pumps.compactMap({ $0 as? AudioPump }).enumerated() { reports[i].frames = pump.frames }

        // Same length, or the original stays.
        let durationAfter = try await AVURLAsset(url: temp).load(.duration)
        let beforeMs = Int64((durationBefore.seconds * 1000).rounded())
        let afterMs = Int64((durationAfter.seconds * 1000).rounded())
        guard abs(afterMs - beforeMs) <= 50 else {
            throw CaptureError.writer("the polished recording is \(afterMs) ms, the original \(beforeMs) ms")
        }

        var backupPath: String?
        if let backupFolder {
            try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
            let copy = backupFolder.appendingPathComponent(recording.lastPathComponent)
            if !FileManager.default.fileExists(atPath: copy.path) {
                try FileManager.default.copyItem(at: recording, to: copy)
            }
            backupPath = copy.path
        }
        _ = try FileManager.default.replaceItemAt(recording, withItemAt: temp)

        let report = Report(version: version, input: usedRaw ? "raw" : "recording", tracks: reports,
                            durationBeforeMs: beforeMs, durationAfterMs: afterMs,
                            elapsedMs: Int64(Date().timeIntervalSince(started) * 1000), backup: backupPath,
                            polishedAt: ISO8601DateFormatter().string(from: Date()))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        try encoder.encode(report).write(to: reportURL(for: recording), options: .atomic)
        return report
    }

    static func defaultLayout(count: Int) -> [AudioTrack] {
        let sources: [AudioTrack.Source] = [.mix, .system, .microphone, .meeting]
        return (0..<count).map { AudioTrack(index: $0 + 1, source: $0 < sources.count ? sources[$0] : .meeting) }
    }

    /// AAC at the highest bit rate that players take everywhere. The audio
    /// is a small part of the file next to the video.
    static func aacSettings(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: channels == 1 ? 128_000 : 256_000,
         AVEncoderAudioQualityKey: AVAudioQuality.max.rawValue]
    }

    private static func channelCount(of track: AVAssetTrack) async throws -> Int {
        let descriptions = try await track.load(.formatDescriptions)
        let channels = descriptions.first
            .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 2
        return max(1, min(2, Int(channels)))
    }

    private static func rounded(_ x: Double) -> Double { (x * 10).rounded() / 10 }

    enum TrackInput: Sendable {
        case raw(URL, channels: Int)
        case track(URL, trackID: CMPersistentTrackID, channels: Int)

        func open() async throws -> PCMReading {
            switch self {
            case let .raw(url, _): return try RawFileReader(url: url)
            case let .track(url, trackID, channels): return try await TrackReader(url: url, trackID: trackID, channels: channels)
            }
        }
    }
}

// MARK: - Readers

/// A raw sidecar: 48 kHz float.
final class RawFileReader: PCMReading {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    let channels: Int

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        channels = Int(file.processingFormat.channelCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384) else {
            throw CaptureError.writer("cannot allocate an audio buffer")
        }
        self.buffer = buffer
    }

    func read() throws -> [[Float]]? {
        guard file.framePosition < file.length else { return nil }
        try file.read(into: buffer, frameCount: 16_384)
        let n = Int(buffer.frameLength)
        guard n > 0, let data = buffer.floatChannelData else { return nil }
        return (0..<channels).map { Array(UnsafeBufferPointer(start: data[$0], count: n)) }
    }
}

/// One audio track of a recording, decoded to 48 kHz float. The reader
/// trims the encoder delay, so sample 0 is time 0.
final class TrackReader: PCMReading {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    let channels: Int

    init(url: URL, trackID: CMPersistentTrackID, channels: Int) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTrack(withTrackID: trackID) else {
            throw CaptureError.writer("no track \(trackID) in \(url.lastPathComponent)")
        }
        self.channels = channels
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: RecordingPolish.sampleRate,
            AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true, AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CaptureError.writer("cannot read track \(trackID)") }
    }

    func read() throws -> [[Float]]? {
        guard let sample = output.copyNextSampleBuffer() else {
            if reader.status == .failed { throw reader.error ?? CaptureError.writer("audio read failed") }
            return nil
        }
        guard let pcm = try AudioBuffers.pcmBuffer(from: sample), let data = pcm.floatChannelData else { return [] }
        let n = Int(pcm.frameLength)
        let have = Int(pcm.format.channelCount)
        return (0..<channels).map { Array(UnsafeBufferPointer(start: data[min($0, have - 1)], count: n)) }
    }
}

// MARK: - Pumps

protocol Pump: AnyObject, Sendable {
    var failure: String? { get }
    func start(_ done: @escaping @Sendable () -> Void)
}

final class CopyPump: Pump, @unchecked Sendable {
    private let pump: TrackPump
    init(_ pump: TrackPump) { self.pump = pump }
    var failure: String? { pump.failure }
    func start(_ done: @escaping @Sendable () -> Void) { pump.start(done) }
}

/// Feeds polished PCM to an AAC writer input, on its own queue.
final class AudioPump: Pump, @unchecked Sendable {
    private let chains: [(PolishChain, Float)]
    private let channels: Int
    private let input: AVAssetWriterInput
    private let queue: DispatchQueue
    private let limiter: PeakLimiter?
    private var finished = false
    private var ended: [Bool]
    private var pending: [[[Float]]]
    private var limiterFlushed = false
    private var totalIn: Int64 = 0
    private(set) var frames: Int64 = 0
    private(set) var failure: String?
    private let format: AVAudioFormat

    /// The track ends here, as the original did: a shorter source is padded
    /// with silence, a longer one is cut.
    private let targetFrames: Int64

    init(chains: [(PolishChain, Float)], channels: Int, input: AVAssetWriterInput, targetFrames: Int64,
         ceiling: Float, label: String) {
        self.chains = chains
        self.targetFrames = targetFrames
        self.channels = channels
        self.input = input
        queue = DispatchQueue(label: "annotate.polish.audio\(label)")
        // A sum of tracks goes through one more limiter.
        limiter = chains.count > 1 ? PeakLimiter(channels: channels, sampleRate: RecordingPolish.sampleRate, ceiling: ceiling) : nil
        ended = Array(repeating: false, count: chains.count)
        pending = Array(repeating: Array(repeating: [], count: channels), count: chains.count)
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: RecordingPolish.sampleRate,
                               channels: AVAudioChannelCount(channels), interleaved: false)!
    }

    func start(_ done: @escaping @Sendable () -> Void) {
        input.requestMediaDataWhenReady(on: queue) { [self] in
            guard !finished else { return }
            while input.isReadyForMoreMediaData {
                do {
                    guard frames < targetFrames, var block = try nextBlock() ?? padding() else {
                        finished = true
                        input.markAsFinished()
                        done()
                        return
                    }
                    if block[0].isEmpty { continue }
                    let over = Int(Int64(block[0].count) - (targetFrames - frames))
                    if over > 0 { for c in 0..<channels { block[c].removeLast(over) } }
                    try append(block)
                } catch {
                    failure = "audio: \(error)"
                    finished = true
                    input.markAsFinished()
                    done()
                    return
                }
            }
        }
    }

    /// Silence up to the length of the original track, in pieces of 1 s.
    private func padding() -> [[Float]]? {
        let n = Int(min(48_000, targetFrames - frames))
        return n > 0 ? Array(repeating: Array(repeating: 0, count: n), count: channels) : nil
    }

    /// Mapped to the channels of this track: mono sources to both sides of a
    /// stereo mix, stereo sources averaged for a mono track.
    private func fit(_ x: [[Float]]) -> [[Float]] {
        if x.count == channels { return x }
        if channels == 2 { return [x[0], x[0]] }
        let n = x[0].count
        return [(0..<n).map { i in (x[0][i] + x[1][i]) / 2 }]
    }

    private func nextBlock() throws -> [[Float]]? {
        if chains.count == 1 {
            guard let block = try chains[0].0.next() else { return nil }
            return fit(block)
        }
        // Sum the chains sample by sample. A chain that ended adds silence.
        for i in chains.indices where !ended[i] && pending[i][0].count < 16_384 {
            if let block = try chains[i].0.next() {
                let fitted = fit(block)
                for c in 0..<channels { pending[i][c] += fitted[c] }
            } else {
                ended[i] = true
            }
        }
        let live = chains.indices.filter { !ended[$0] }
        let ready: Int
        if live.isEmpty {
            ready = chains.indices.map { pending[$0][0].count }.max() ?? 0
        } else {
            ready = live.map { pending[$0][0].count }.min() ?? 0
        }
        var sum = [[Float]](repeating: [Float](repeating: 0, count: ready), count: channels)
        for i in chains.indices {
            let take = min(ready, pending[i][0].count)
            for c in 0..<channels {
                for j in 0..<take { sum[c][j] += pending[i][c][j] * chains[i].1 }
                pending[i][c].removeFirst(take)
            }
        }
        totalIn += Int64(ready)
        guard let limiter else { return sum }
        if ready == 0 && live.isEmpty {
            guard !limiterFlushed else { return nil }
            limiterFlushed = true
            sum = Array(repeating: Array(repeating: 0, count: limiter.latency), count: channels)
        }
        var out = limiter.process(sum)
        let keep = Int(min(Int64(out[0].count), totalIn - frames))
        if keep < out[0].count { for c in 0..<channels { out[c].removeLast(out[c].count - keep) } }
        if keep == 0 && limiterFlushed { return nil }
        return out
    }

    private func append(_ block: [[Float]]) throws {
        let n = block[0].count
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
              let data = pcm.floatChannelData else { throw CaptureError.writer("cannot allocate an audio buffer") }
        pcm.frameLength = AVAudioFrameCount(n)
        for c in 0..<channels { block[c].withUnsafeBufferPointer { data[c].update(from: $0.baseAddress!, count: n) } }
        let pts = CMTime(value: frames, timescale: CMTimeScale(RecordingPolish.sampleRate))
        let sample = try AudioBuffers.sampleBuffer(from: pcm, presentationTime: pts)
        guard input.append(sample) else { throw CaptureError.writer("append failed") }
        frames += Int64(n)
    }
}
