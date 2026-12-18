import Foundation

/// Checks that a session folder keeps the contract in `docs/session-format.md`.
public enum SessionVerifier {
    public struct Issue: Sendable, Equatable, CustomStringConvertible {
        public enum Severity: String, Sendable { case error, warning }
        public var severity: Severity
        public var message: String
        public var description: String { "\(severity.rawValue): \(message)" }
    }

    public struct Report: Sendable {
        public var manifest: SessionManifest?
        public var issues: [Issue]
        public var errors: [Issue] { issues.filter { $0.severity == .error } }
        public var isValid: Bool { errors.isEmpty }
    }

    public static func verify(folder: URL) -> Report {
        var issues: [Issue] = []
        func error(_ m: String) { issues.append(Issue(severity: .error, message: m)) }
        func warning(_ m: String) { issues.append(Issue(severity: .warning, message: m)) }
        let fm = FileManager.default
        // A file that the storage moved to the sync destination counts as present.
        let offloaded = OffloadManifest.load(folder: folder).files
        func exists(_ relative: String) -> Bool {
            fm.fileExists(atPath: folder.appendingPathComponent(relative).path) || offloaded[relative] != nil
        }

        let manifest: SessionManifest
        do {
            manifest = try SessionStore.load(folder: folder)
        } catch {
            return Report(manifest: nil, issues: [Issue(severity: .error,
                                                        message: "session.json does not load: \(error)")])
        }

        if manifest.schemaVersion != AnnotateVersion.schema {
            error("schema_version is \(manifest.schemaVersion), expected \(AnnotateVersion.schema)")
        }
        if manifest.id != folder.lastPathComponent {
            error("id \"\(manifest.id)\" is not the folder name \"\(folder.lastPathComponent)\"")
        }
        if !manifest.id.hasPrefix(manifest.startedAt.folderName) {
            error("folder name does not begin with the start time \(manifest.startedAt.folderName)")
        }
        if let ended = manifest.endedAt {
            if ended < manifest.startedAt { error("session ends before it starts") }
        } else {
            warning("session has no end time. Run: annotate sessions rebuild")
        }
        if !exists(SessionStore.eventsName) { warning("events.jsonl is missing") }
        if !exists(SessionStore.markdownName) { warning("SESSION.md is missing") }

        for r in manifest.recordings {
            let ext = (r.file as NSString).pathExtension
            if r.file != Recording.fileName(startedAt: r.startedAt, ext: ext) {
                error("recording \(r.file): the name does not match started_at \(r.startedAt.fileName)")
            }
            if !exists(r.file) { error("recording \(r.file): the file is missing") }
            if let ended = r.endedAt {
                if ended < r.startedAt { error("recording \(r.file): ends before it starts") }
            } else {
                warning("recording \(r.file): no end time")
            }
        }

        var previous: UTCStamp?
        for m in manifest.moments {
            if m.id != m.endedAt.fileName {
                error("moment \(m.id): the id does not match ended_at \(m.endedAt.fileName)")
            }
            if m.startedAt > m.endedAt { error("moment \(m.id): starts after it ends") }
            if let p = previous, m.endedAt < p { error("moment \(m.id): moments are not in time order") }
            previous = m.endedAt
            if m.strokes.isEmpty { error("moment \(m.id): no strokes") }
            if m.strokes.contains(where: { $0.points.contains { !(0...1).contains($0.x) || !(0...1).contains($0.y) } }) {
                warning("moment \(m.id): a point is outside the display")
            }
            if let shot = m.screenshot {
                if shot != "\(SessionStore.momentsDir)/\(m.id).png" {
                    error("moment \(m.id): the screenshot name \(shot) does not match the id")
                }
                if !exists(shot) { error("moment \(m.id): the screenshot \(shot) is missing") }
            } else {
                warning("moment \(m.id): no screenshot")
            }
            if !exists("\(SessionStore.momentsDir)/\(m.id).json") {
                warning("moment \(m.id): the moment JSON file is missing")
            }
            switch (m.recording, m.videoOffsetMs) {
            case (nil, nil):
                break
            case (let file?, let offset?):
                guard let r = manifest.recordings.first(where: { $0.file == file }) else {
                    error("moment \(m.id): the recording \(file) is not in the manifest")
                    break
                }
                let expected = r.offsetMs(at: m.endedAt)
                // A joined file is measured: a moment at the very end of a part can land at its edge.
                let slack: Int64 = r.parts == nil ? 0 : 1_000
                if abs(offset - expected) > slack {
                    error("moment \(m.id): video_offset_ms is \(offset), but ended_at minus the recording start is \(expected)")
                }
                if offset < 0 { error("moment \(m.id): the moment is before the recording") }
                if let d = r.durationMs, offset > d { error("moment \(m.id): the moment is after the recording") }
            default:
                error("moment \(m.id): recording and video_offset_ms must be set together")
            }
        }

        if let t = manifest.transcript {
            if !exists(t) {
                error("transcript \(t): the file is missing")
            } else if let segments = try? SessionStore.loadTranscript(folder: folder) {
                if zip(segments, segments.dropFirst()).contains(where: { $0.startedAt > $1.startedAt }) {
                    error("transcript: segments are not in time order")
                }
                if segments.contains(where: { $0.endedAt < $0.startedAt }) {
                    error("transcript: a segment ends before it starts")
                }
            } else {
                error("transcript \(t): the file does not decode")
            }
        }
        return Report(manifest: manifest, issues: issues)
    }
}
