import AnnotateCore
import Foundation

/// Combines finished sessions into one that plays with no gap: joins the
/// recordings, writes the session, then puts the sources away.
///
/// The work happens in a hidden folder next to the sessions. Nothing is
/// put away until the combined session is whole, so a failure or a crash
/// leaves the sources as they were. The combined folder takes the name
/// that the oldest source would get, which is usually its own name.
public enum SessionCombine {
    public struct Outcome: Sendable {
        public var folder: URL
        public var manifest: SessionManifest
        /// Where each source went, for an undo: original folder, then where it is now.
        public var putAway: [(original: URL, now: URL)]
        /// The combined session needs a transcript of the joined file.
        public var needsTranscript: Bool
        /// False when the recordings had to be encoded again.
        public var copied: Bool
    }

    /// The prefix of the hidden work folder. Leftovers of a crash can be deleted.
    public static let workPrefix = ".combining-"

    /// - Parameter putAway: moves one source out of `root` and returns where
    ///   it went. The app moves it to the Trash.
    public static func run(_ folders: [URL], root: URL,
                           putAway: (URL) throws -> URL) async throws -> Outcome {
        let fm = FileManager.default
        let plan = try SessionCombiner.plan(folders)
        let work = root.appendingPathComponent(workPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        var keepWork = false
        defer { if !keepWork { try? fm.removeItem(at: work) } }

        var joined: SessionCombiner.Joined?
        var copied = true
        if let file = plan.recordingFile {
            let inputs = plan.media.map { RecordingJoiner.Input(url: $0.url, audioTracks: $0.recording.audioTracks) }
            let out = try await RecordingJoiner.join(inputs, to: work.appendingPathComponent(file))
            let codecs = Set(plan.media.compactMap(\.recording.codec))
            joined = SessionCombiner.Joined(partDurationsMs: out.partDurationsMs, widthPx: out.widthPx, heightPx: out.heightPx,
                                            codec: out.copied && codecs.count == 1 ? codecs.first : (out.copied ? nil : "h264"),
                                            audioTracks: out.audioTracks)
            copied = out.copied
        }
        let result = try SessionCombiner.write(plan, joined: joined, to: work)

        // The combined session is whole. Now the sources go.
        var moved: [(original: URL, now: URL)] = []
        do {
            for source in plan.sources { moved.append((source.folder, try putAway(source.folder))) }
        } catch {
            for m in moved.reversed() { try? fm.moveItem(at: m.now, to: m.original) }
            throw error
        }
        var target = root.appendingPathComponent(plan.folderName, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = root.appendingPathComponent("\(plan.folderName) \(n)", isDirectory: true)
            n += 1
        }
        do {
            try fm.moveItem(at: work, to: target)
        } catch {
            for m in moved.reversed() { try? fm.moveItem(at: m.now, to: m.original) }
            throw error
        }
        keepWork = true
        let manifest = try SessionCombiner.settle(folder: target)
        return Outcome(folder: target, manifest: manifest, putAway: moved,
                       needsTranscript: result.needsTranscript, copied: copied)
    }
}
