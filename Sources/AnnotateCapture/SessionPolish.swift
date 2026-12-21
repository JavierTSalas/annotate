import AnnotateCore
import Foundation

/// Polishes the audio of every recording of a session. See `RecordingPolish`.
public enum SessionPolish {
    public struct RecordingResult: Sendable, Codable, Equatable {
        public var file: String
        public var report: RecordingPolish.Report?
        public var skipped: String?
        public var error: String?
    }

    public struct Result: Sendable, Codable, Equatable {
        public var session: String
        public var recordings: [RecordingResult]
    }

    /// - Parameter backupRoot: when set, each original is copied to
    ///   `<backupRoot>/<session>/` before it is replaced.
    public static func polish(folder: URL, backupRoot: URL? = nil, force: Bool = false) async -> Result {
        var result = Result(session: folder.lastPathComponent, recordings: [])
        guard let manifest = try? SessionStore.load(folder: folder) else { return result }
        for recording in manifest.recordings {
            let url = folder.appendingPathComponent(recording.file)
            var row = RecordingResult(file: recording.file)
            if !FileManager.default.fileExists(atPath: url.path) {
                row.skipped = "no file"
            } else if !force, RecordingPolish.isPolished(url) {
                row.skipped = "polished already"
            } else if url.pathExtension.lowercased() != "mp4" {
                // An audio-only file is what a crash salvage left: kept as it is.
                row.skipped = "audio-only recording"
            } else if recording.parts != nil {
                // A combined file is polished in its sessions before the join.
                row.skipped = "combined recording"
            } else {
                do {
                    row.report = try await RecordingPolish.polish(
                        recording: url, tracks: recording.audioTracks,
                        backupFolder: backupRoot?.appendingPathComponent(folder.lastPathComponent, isDirectory: true),
                        force: force)
                } catch {
                    row.error = "\(error)"
                }
            }
            result.recordings.append(row)
        }
        return result
    }
}
