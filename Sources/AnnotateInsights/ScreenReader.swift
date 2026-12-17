import AnnotateCore
import AVFoundation
import Foundation
import ImageIO
import Vision

/// Reads the text that was visible on screen, with Vision, on this Mac. It
/// makes "the slide with the hosting costs" findable when nobody said it.
public enum ScreenReader {
    /// The text of an image, largest first, so that headings lead.
    public static func text(of image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        // Text of body size and up. Smaller text is slow to read and mostly noise.
        request.minimumTextHeight = 0.011
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return "" }
        var lines: [(height: CGFloat, text: String)] = []
        for observation in request.results ?? [] {
            guard let best = observation.topCandidates(1).first, best.confidence >= 0.4,
                  best.string.filter(\.isLetter).count >= 3 else { continue }
            lines.append((observation.boundingBox.height, best.string))
        }
        lines.sort { $0.height > $1.height }
        return lines.prefix(120).map(\.text).joined(separator: "\n")
    }

    /// The text of a screenshot file. Nil when the file is not an image.
    public static func text(ofImageAt url: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return text(of: image)
    }

    /// The times to look at in a recording: soon after each window change, and at
    /// least once a minute, at most `limit` frames over the whole length.
    public static func sampleTimes(durationMs: Int64, changesMs: [Int64], limit: Int = 60) -> [Int64] {
        guard durationMs > 0 else { return [] }
        let last = max(0, durationMs - 200)
        var times = Set(changesMs.map { min(max(0, $0 + 1_200), last) })
        times.insert(min(1_000, last))
        let step = max(Int64(60_000), durationMs / Int64(max(limit / 2, 1)))
        var t = step
        while t < durationMs { times.insert(t); t += step }
        // Two frames within four seconds show the same screen.
        var out: [Int64] = []
        for t in times.sorted() where out.last.map({ t - $0 >= 4_000 }) ?? true { out.append(t) }
        guard out.count > limit else { return out }
        return (0..<limit).map { out[$0 * out.count / limit] }
    }

    /// The text of a recording at the sample times. Each line counts once, where it first shows.
    public static func text(ofRecordingAt url: URL, changesMs: [Int64]) async -> [(offsetMs: Int64?, text: String)] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 1)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 1)
        var seen = Set<String>(), out: [(offsetMs: Int64?, text: String)] = []
        for ms in sampleTimes(durationMs: Int64(duration.seconds * 1000), changesMs: changesMs) {
            if Task.isCancelled { return out }
            guard let image = try? await generator.image(at: CMTime(value: ms, timescale: 1000)).image else { continue }
            let fresh = text(of: image).split(separator: "\n").filter { seen.insert($0.lowercased()).inserted }
            if !fresh.isEmpty { out.append((ms, fresh.joined(separator: "\n"))) }
        }
        return out
    }

    /// Reads every screenshot and recording of a session that nobody read yet, into the index.
    /// Returns true when there was something new.
    @discardableResult
    public static func readNew(_ entry: LibraryEntry, library: SessionLibrary) async -> Bool {
        let files = library.unreadFiles(entry)
        guard !files.isEmpty, let manifest = try? SessionStore.load(folder: entry.folder) else { return false }
        let base = manifest.recordings.first?.startedAt ?? manifest.startedAt
        for (file, stamp) in files {
            if Task.isCancelled { return false }
            let url = entry.folder.appendingPathComponent(file)
            var lines: [(offsetMs: Int64?, text: String)] = []
            if let moment = manifest.moments.first(where: { $0.screenshot == file }) {
                let at = moment.videoOffsetMs ?? moment.endedAt.milliseconds(since: base)
                if let text = text(ofImageAt: url), !text.isEmpty { lines = [(at, text)] }
            } else if let recording = manifest.recordings.first(where: { $0.file == file }) {
                let changes = (manifest.screens ?? []).map { $0.at.milliseconds(since: recording.startedAt) }
                lines = await text(ofRecordingAt: url, changesMs: changes)
            }
            if Task.isCancelled { return false }
            library.addSeenText(entry, file: file, stamp: stamp, lines: lines)
        }
        library.reindex(entry)
        return true
    }
}
