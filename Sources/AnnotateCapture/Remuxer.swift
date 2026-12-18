import AVFoundation
import CoreMedia
import Foundation

/// Rewrites a finished recording so a `<video>` element seeks well in it.
///
/// `ScreenRecorder` writes a fragmented MP4, so a killed recording plays up
/// to the last fragment. A fragmented file has no full sample index. Safari
/// and Chrome seek poorly in it from a `file://` page. After a normal stop,
/// the remuxer copies every sample to a regular MP4 with the `moov` box
/// first. There is no re-encode. Track order and timing stay the same.
public enum Remuxer {
    /// Rewrites a finished recording as a regular (non-fragmented) MP4 with
    /// the `moov` box first. No re-encode, same track order, same timing.
    ///
    /// Writes a hidden temporary file in the same folder, then replaces the
    /// original with `FileManager.replaceItemAt`. If anything fails, the
    /// original stays and the error is thrown.
    public static func optimizeForPlayback(_ url: URL) async throws {
        let folder = url.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).remux-\(UUID().uuidString).mp4")
        do {
            try await remux(from: url, to: temp)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// True when the file has a `moov` box before the first `mdat` box and
    /// no `moof` box. Reads only the top-level box headers.
    public static func isFastStart(_ url: URL) throws -> Bool {
        let boxes = try topLevelBoxes(url)
        guard let moov = boxes.firstIndex(of: "moov"), !boxes.contains("moof") else { return false }
        guard let mdat = boxes.firstIndex(of: "mdat") else { return true }
        return moov < mdat
    }

    /// The types of the top-level MP4 boxes, in file order. Reads only the
    /// box headers. Handles 64-bit sizes. A last box that runs past the end
    /// of the file is listed, and the scan stops there.
    public static func topLevelBoxes(_ url: URL) throws -> [String] {
        try boxLayout(url).map(\.type)
    }

    /// One top-level box: its type, where it starts and where it ends.
    public struct Box: Sendable, Equatable {
        public var type: String
        public var offset: UInt64
        /// The byte after the box. Past the file size when a crash cut the box.
        public var end: UInt64
    }

    /// The top-level MP4 boxes, in file order. Reads only the box headers.
    /// Handles 64-bit sizes. A last box that runs past the end of the file
    /// is listed with its declared end, and the scan stops there.
    public static func boxLayout(_ url: URL) throws -> [Box] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        var offset: UInt64 = 0
        var boxes: [Box] = []
        while offset + 8 <= fileSize {
            try handle.seek(toOffset: offset)
            guard let header = try handle.read(upToCount: 8), header.count == 8 else { break }
            let bytes = [UInt8](header)
            var size = UInt64(bigEndian32(bytes, 0))
            let type = boxType(bytes[4..<8])
            var headerSize: UInt64 = 8
            if size == 1 {
                guard let large = try handle.read(upToCount: 8), large.count == 8 else {
                    throw CaptureError.writer("\(url.lastPathComponent): box '\(type)' at \(offset) is cut")
                }
                let l = [UInt8](large)
                size = (UInt64(bigEndian32(l, 0)) << 32) | UInt64(bigEndian32(l, 4))
                headerSize = 16
            } else if size == 0 {
                size = fileSize - offset
            }
            guard size >= headerSize else {
                throw CaptureError.writer("\(url.lastPathComponent): box '\(type)' at \(offset) has size \(size)")
            }
            let (next, overflow) = offset.addingReportingOverflow(size)
            boxes.append(Box(type: type, offset: offset, end: overflow ? .max : next))
            if overflow || next > fileSize { break }
            offset = next
        }
        return boxes
    }

    // MARK: - Copy

    static func remux(from source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.load(.tracks).sorted { $0.trackID < $1.trackID }
        guard !tracks.isEmpty else { throw CaptureError.writer("\(source.lastPathComponent) has no tracks") }

        let reader = try AVAssetReader(asset: asset)
        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        var pumps: [TrackPump] = []
        var start = CMTime.positiveInfinity
        var end = CMTime.zero
        for track in tracks {
            let (descriptions, range, transform, timeScale) = try await track.load(
                .formatDescriptions, .timeRange, .preferredTransform, .naturalTimeScale)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw CaptureError.writer("cannot read track \(track.trackID) of \(source.lastPathComponent)")
            }
            reader.add(output)

            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil,
                                           sourceFormatHint: descriptions.first)
            input.expectsMediaDataInRealTime = false
            if track.mediaType == .video {
                input.transform = transform
                if timeScale > 0 { input.mediaTimeScale = timeScale }
            }
            guard writer.canAdd(input) else {
                throw CaptureError.writer("cannot write track \(track.trackID) (\(track.mediaType.rawValue))")
            }
            writer.add(input)

            if range.start.isNumeric, !start.isNumeric || range.start < start { start = range.start }
            if range.end.isNumeric, range.end > end { end = range.end }
            pumps.append(TrackPump(reader: reader, output: output, input: input, trackID: track.trackID))
        }
        if !start.isNumeric { start = .zero }

        guard reader.startReading() else {
            throw CaptureError.writer(reader.error?.localizedDescription ?? "cannot read \(source.lastPathComponent)")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw CaptureError.writer(writer.error?.localizedDescription ?? "cannot write \(destination.lastPathComponent)")
        }
        // The reader gives samples on the movie timeline. Start where the
        // earliest track starts, so every time stays where it was.
        writer.startSession(atSourceTime: start)

        // Each track runs on its own queue. The writer interleaves tracks, so
        // one track at a time would wait forever for the others.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for pump in pumps {
                group.enter()
                pump.start { group.leave() }
            }
            group.notify(queue: .global()) { continuation.resume() }
        }

        let failures = pumps.compactMap(\.failure)
        if !failures.isEmpty || reader.status == .failed || writer.status != .writing {
            let message = failures.first ?? reader.error?.localizedDescription ?? writer.error?.localizedDescription
                ?? "writer status \(writer.status.rawValue)"
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw CaptureError.writer(message)
        }
        if end > start { writer.endSession(atSourceTime: end) }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw CaptureError.writer(writer.error?.localizedDescription ?? "finishWriting status \(writer.status.rawValue)")
        }
    }

    private static func bigEndian32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        (UInt32(bytes[at]) << 24) | (UInt32(bytes[at + 1]) << 16) | (UInt32(bytes[at + 2]) << 8) | UInt32(bytes[at + 3])
    }

    private static func boxType(_ bytes: ArraySlice<UInt8>) -> String {
        String(bytes.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "?" })
    }
}

/// Copies the samples of one track from the reader to the writer.
///
/// AVFoundation calls the block on the pump's own serial queue. All mutable
/// state is touched only on that queue, and `failure` is read only after
/// `done` runs. That is why the class is `@unchecked Sendable`.
private final class TrackPump: @unchecked Sendable {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let input: AVAssetWriterInput
    private let trackID: CMPersistentTrackID
    private let queue: DispatchQueue
    private var finished = false
    private(set) var failure: String?

    init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput,
         trackID: CMPersistentTrackID) {
        self.reader = reader
        self.output = output
        self.input = input
        self.trackID = trackID
        queue = DispatchQueue(label: "annotate.remux.track\(trackID)")
    }

    func start(_ done: @escaping @Sendable () -> Void) {
        input.requestMediaDataWhenReady(on: queue) { [self] in
            guard !finished else { return }
            while input.isReadyForMoreMediaData {
                guard let sample = output.copyNextSampleBuffer() else {
                    if reader.status == .failed {
                        failure = "track \(trackID): " + (reader.error?.localizedDescription ?? "read failed")
                    }
                    finish(done)
                    return
                }
                guard input.append(sample) else {
                    failure = "track \(trackID): append failed"
                    // Ends the other tracks too: their reads return nil.
                    reader.cancelReading()
                    finish(done)
                    return
                }
            }
        }
    }

    private func finish(_ done: @Sendable () -> Void) {
        finished = true
        input.markAsFinished()
        done()
    }
}
