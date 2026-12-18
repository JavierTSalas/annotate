import AnnotateCore
import AVFoundation
import CoreMedia
import Foundation

/// Joins recordings into one file that plays with no gap between them.
///
/// The parts follow each other on one timeline. Audio tracks are matched by
/// source (mix, system, microphone, meeting), not by number, so a part with
/// fewer tracks leaves silence in the others. A part with no video (a
/// crash that saved only audio) leaves the picture empty for its length.
///
/// The samples are copied with no re-encode. When the parts cannot share a
/// track as they are, the file is encoded again at the highest quality.
public enum RecordingJoiner {
    public struct Input: Sendable {
        public var url: URL
        /// The audio tracks of the file as `session.json` lists them.
        public var audioTracks: [AudioTrack]

        public init(url: URL, audioTracks: [AudioTrack]) {
            self.url = url
            self.audioTracks = audioTracks
        }
    }

    public struct Output: Sendable, Equatable {
        /// The length of each input in the new file, in input order.
        public var partDurationsMs: [Int64]
        public var widthPx: Int?
        public var heightPx: Int?
        /// The tracks of the new file.
        public var audioTracks: [AudioTrack]
        /// False when the file had to be encoded again.
        public var copied: Bool
    }

    /// The source order of the tracks in a joined file: the standard layout first.
    static let sourceOrder: [AudioTrack.Source] = [.mix, .system, .microphone, .meeting]

    /// Writes the joined file to `destination`. Throws, and leaves no file,
    /// when no part has media or the export fails.
    public static func join(_ inputs: [Input], to destination: URL) async throws -> Output {
        guard !inputs.isEmpty else { throw CaptureError.writer("nothing to join") }

        // Read every part first, so the tracks are made in a fixed order: video, then audio.
        struct Part {
            var asset: AVURLAsset
            var length: CMTime
            var video: AVAssetTrack?
            var audio: [AVAssetTrack]
            var layout: [AudioTrack]
        }
        var parts: [Part] = []
        for input in inputs {
            let asset = AVURLAsset(url: input.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let length = try await asset.load(.duration)
            guard length.isNumeric, length > .zero else {
                throw CaptureError.writer("\(input.url.lastPathComponent) has no length")
            }
            let audio = try await asset.loadTracks(withMediaType: .audio).sorted { $0.trackID < $1.trackID }
            parts.append(Part(asset: asset, length: length, video: try await asset.loadTracks(withMediaType: .video).first,
                              audio: audio, layout: layout(listed: input.audioTracks, count: audio.count)))
        }

        let composition = AVMutableComposition()
        var video: AVMutableCompositionTrack?
        if let first = parts.lazy.compactMap(\.video).first {
            video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            video?.preferredTransform = try await first.load(.preferredTransform)
        }
        // One track for every source that some part has.
        let sources = sourceOrder.filter { s in parts.contains { $0.layout.contains { $0.source == s } } }
        var audio: [AudioTrack.Source: AVMutableCompositionTrack] = [:]
        for source in sources {
            audio[source] = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        }
        var enabledSet = Set<AudioTrack.Source>()

        var durations: [Int64] = []
        var size: (Int, Int)?
        var cursor = CMTime.zero
        for part in parts {
            let span = CMTimeRange(start: .zero, duration: part.length)
            if let track = part.video, let video {
                let (range, natural) = try await track.load(.timeRange, .naturalSize)
                if size == nil { size = (Int(natural.width), Int(natural.height)) }
                try insert(track, range: range.intersection(span), into: video, at: cursor)
            }
            for entry in part.layout where entry.index >= 1 && entry.index <= part.audio.count {
                guard let target = audio[entry.source] else { continue }
                let track = part.audio[entry.index - 1]
                let (range, enabled) = try await track.load(.timeRange, .isEnabled)
                // The first part that has the source decides if its track plays by default, as the recorder made it.
                if enabledSet.insert(entry.source).inserted { target.isEnabled = enabled }
                try insert(track, range: range.intersection(span), into: target, at: cursor)
            }
            durations.append(Int64((part.length.seconds * 1000).rounded()))
            cursor = cursor + part.length
        }

        // Pad every track to the end, so the last part is whole on every track.
        for track in [video].compactMap({ $0 }) + Array(audio.values) {
            let end = track.segments.isEmpty ? .zero : track.timeRange.end
            if end < cursor { track.insertEmptyTimeRange(CMTimeRange(start: end, end: cursor)) }
        }
        guard video != nil || !audio.isEmpty else { throw CaptureError.writer("no part has video or audio") }

        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        var copied = true
        do {
            try await export(composition, preset: AVAssetExportPresetPassthrough, to: destination)
        } catch {
            // Parts of different sizes or codecs cannot always share one track as they are.
            try? fm.removeItem(at: destination)
            copied = false
            try await export(composition, preset: AVAssetExportPresetHighestQuality, to: destination)
        }

        let check = AVURLAsset(url: destination)
        let made = try await check.load(.duration)
        let expected = cursor.seconds
        guard made.isNumeric, abs(made.seconds - expected) <= max(1.0, expected * 0.01) else {
            try? fm.removeItem(at: destination)
            throw CaptureError.writer("joined file is \(made.seconds) s, expected \(expected) s")
        }
        let madeAudio = try await check.loadTracks(withMediaType: .audio).count
        let tracks = sources.prefix(madeAudio).enumerated().map { AudioTrack(index: $0.offset + 1, source: $0.element) }
        return Output(partDurationsMs: durations, widthPx: size?.0, heightPx: size?.1, audioTracks: tracks, copied: copied)
    }

    /// The audio tracks of one input. A recording with no list is an early
    /// recording: one track is the mix, two are system audio and the microphone.
    static func layout(listed: [AudioTrack], count: Int) -> [AudioTrack] {
        if !listed.isEmpty { return listed }
        switch count {
        case 0: return []
        case 1: return [AudioTrack(index: 1, source: .mix)]
        default: return [AudioTrack(index: 1, source: .system), AudioTrack(index: 2, source: .microphone)]
        }
    }

    private static func insert(_ track: AVAssetTrack, range: CMTimeRange, into target: AVMutableCompositionTrack,
                               at cursor: CMTime) throws {
        guard range.duration > .zero else { return }
        let at = cursor + range.start
        let end = target.timeRange.end
        if target.segments.isEmpty {
            if at > .zero { target.insertEmptyTimeRange(CMTimeRange(start: .zero, end: at)) }
        } else if end < at {
            target.insertEmptyTimeRange(CMTimeRange(start: end, end: at))
        }
        try target.insertTimeRange(range, of: track, at: at)
    }

    private static func export(_ asset: AVAsset, preset: String, to url: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw CaptureError.writer("cannot export with \(preset)")
        }
        session.shouldOptimizeForNetworkUse = true
        try await session.export(to: url, as: .mp4)
    }
}
