import AnnotateCore
import AVFoundation
import Foundation

/// Copies one audio track of a recording to its own `.m4a` file, with no
/// re-encode. The transcript reads each track on its own.
///
/// Audio track 1 is system audio (speaker `others`). Audio track 2 is the
/// microphone (speaker `me`). The numbers match `Recording.audioTracks[].index`.
/// Sample 0 of the extracted file is frame 0 of the video, so a position in
/// the file plus the recording `started_at` is a UTC time.
public enum AudioTrackExtractor {
    /// - Parameters:
    ///   - recording: the `.mp4` file.
    ///   - index: the audio track number, 1-based, as in `session.json`.
    ///   - destination: the `.m4a` file to write. It is replaced.
    public static func extract(from recording: URL, index: Int, to destination: URL) async throws {
        let asset = AVURLAsset(url: recording)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard index >= 1, index <= tracks.count else {
            throw CaptureError.writer("\(recording.lastPathComponent) has \(tracks.count) audio tracks, not \(index)")
        }
        let track = tracks[index - 1]
        let (descriptions, range) = try await track.load(.formatDescriptions, .timeRange)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)

        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: descriptions.first)
        input.expectsMediaDataInRealTime = false
        writer.add(input)

        guard reader.startReading() else { throw reader.error ?? CaptureError.writer("cannot read \(recording.path)") }
        guard writer.startWriting() else { throw writer.error ?? CaptureError.writer("cannot write \(destination.path)") }
        // Keep the track's own start, so sample 0 stays frame 0 of the video.
        writer.startSession(atSourceTime: range.start)

        while let sample = output.copyNextSampleBuffer() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard input.append(sample) else {
                reader.cancelReading()
                throw writer.error ?? CaptureError.writer("audio append failed")
            }
        }
        if reader.status == .failed { throw reader.error ?? CaptureError.writer("audio read failed") }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? CaptureError.writer("finishWriting status \(writer.status.rawValue)")
        }
    }

    /// Extracts every audio track of a recording into `folder`.
    /// File names: `<recording name>.track<N>-<source>.m4a`.
    /// - Returns: the files, in track order, with the track each came from.
    @discardableResult
    public static func extractAll(recording: Recording, sessionFolder: URL, to folder: URL) async throws
        -> [(track: AudioTrack, file: URL)] {
        let source = sessionFolder.appendingPathComponent(recording.file)
        let stem = (recording.file as NSString).deletingPathExtension
        var result: [(AudioTrack, URL)] = []
        for track in recording.audioTracks.sorted(by: { $0.index < $1.index }) {
            let file = folder.appendingPathComponent("\(stem).track\(track.index)-\(track.source.rawValue).m4a")
            try await extract(from: source, index: track.index, to: file)
            result.append((track, file))
        }
        return result
    }
}
