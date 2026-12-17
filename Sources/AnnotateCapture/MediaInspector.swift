import AVFoundation
import CoreMedia
import Foundation

/// Reads a recording the way a player does. Used by tests, by
/// `annotate capture inspect` and by the kill-recovery check.
public enum MediaInspector {
    public struct Track: Sendable, Codable, Equatable {
        public var id: Int
        public var mediaType: String
        public var codec: String
        public var durationSeconds: Double
        public var width: Int?
        public var height: Int?
        public var sampleRate: Double?
        public var channels: Int?
        public var frameRate: Double?
    }

    public struct Report: Sendable, Codable, Equatable {
        public var file: String
        public var bytes: Int64
        public var playable: Bool
        public var durationSeconds: Double
        public var tracks: [Track]

        public var videoTracks: [Track] { tracks.filter { $0.mediaType == "vide" } }
        public var audioTracks: [Track] { tracks.filter { $0.mediaType == "soun" } }
    }

    public static func inspect(_ url: URL) async throws -> Report {
        let asset = AVURLAsset(url: url)
        let (duration, playable, tracks) = try await asset.load(.duration, .isPlayable, .tracks)
        var rows: [Track] = []
        for track in tracks {
            let (range, descriptions, size, fps) = try await track.load(
                .timeRange, .formatDescriptions, .naturalSize, .nominalFrameRate)
            var row = Track(id: Int(track.trackID), mediaType: track.mediaType.rawValue,
                            codec: descriptions.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "none",
                            durationSeconds: range.duration.seconds)
            if track.mediaType == .video {
                row.width = Int(size.width)
                row.height = Int(size.height)
                row.frameRate = Double(fps)
            }
            if track.mediaType == .audio, let d = descriptions.first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                row.sampleRate = asbd.mSampleRate
                row.channels = Int(asbd.mChannelsPerFrame)
            }
            rows.append(row)
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return Report(file: url.path, bytes: bytes, playable: playable,
                      durationSeconds: duration.seconds.isFinite ? duration.seconds : 0, tracks: rows)
    }

    /// Decodes frames from the start and from near the end of the video, as a
    /// player would. Returns the number of video samples read.
    public static func decodeVideo(_ url: URL) async throws -> Int {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return 0 }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CaptureError.writer("cannot read \(url.path)") }
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil { count += 1 }
        }
        if reader.status == .failed { throw reader.error ?? CaptureError.writer("decode failed") }
        return count
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        let text = String(bytes: bytes, encoding: .ascii) ?? "\(code)"
        return text.trimmingCharacters(in: .whitespaces)
    }
}
