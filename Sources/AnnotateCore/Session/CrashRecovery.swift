import Foundation

/// Finds and closes sessions that a crash left open.
///
/// A crash leaves `events.jsonl` with no `session_ended` line, and often a
/// `recording_started` line with no `recording_stopped`. The capture layer
/// repairs the video file and measures it. This type then writes the missing
/// end events and restores `session.json`, so the session opens like any other.
///
/// Linux-safe: it reads and writes JSON only. The media work is in
/// `AnnotateCapture.RecordingSalvage`.
public enum CrashRecovery {
    /// The reason on the end events that recovery writes.
    public static let reason = "crash_recovered"

    /// One session that a crash left open.
    public struct OpenSession: Sendable, Equatable {
        public var folder: URL
        /// Recordings with a start and no stop, oldest first.
        public var openRecordings: [Recording]
        /// The last event in the log: the best end time when no media can be measured.
        public var lastEventAt: UTCStamp
    }

    /// The session folders in `root` that have no `session_ended` event.
    ///
    /// - Parameters:
    ///   - excluding: folders to leave alone, for example the session that is open now.
    ///   - quietFor: a folder is open only when no file in it changed in this
    ///     many seconds. A session that another process records now keeps
    ///     writing its video, so it is left alone.
    public static func openSessions(root: URL, excluding: Set<URL> = [], quietFor seconds: TimeInterval = 60,
                                    now: Date = Date()) -> [OpenSession] {
        let fm = FileManager.default
        let skip = Set(excluding.map(\.standardizedFileURL.path))
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return [] }
        var found: [OpenSession] = []
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard !skip.contains(folder.standardizedFileURL.path),
                  fm.fileExists(atPath: folder.appendingPathComponent(SessionStore.eventsName).path),
                  let open = openSession(folder: folder) else { continue }
            if let changed = newestChange(in: folder), now.timeIntervalSince(changed) < seconds { continue }
            found.append(open)
        }
        return found
    }

    /// The open state of one folder, or nil when the session ended.
    public static func openSession(folder: URL) -> OpenSession? {
        guard let events = try? SessionStore.readEvents(folder: folder), let first = events.first,
              first.type == .sessionStarted, first.session?.demo != true,
              !events.contains(where: { $0.type == .sessionEnded }) else { return nil }
        var open: [Recording] = []
        for event in events {
            guard let recording = event.recording else { continue }
            switch event.type {
            case .recordingStarted: open.append(recording)
            case .recordingStopped: open.removeAll { $0.file == recording.file }
            default: break
            }
        }
        return OpenSession(folder: folder, openRecordings: open, lastEventAt: events.last?.at ?? first.at)
    }

    /// The newest modification time of a file in the folder or in `raw/`.
    static func newestChange(in folder: URL) -> Date? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        var files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        files += (try? fm.contentsOfDirectory(at: folder.appendingPathComponent("raw", isDirectory: true),
                                              includingPropertiesForKeys: keys)) ?? []
        return files.compactMap { try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate }.max()
    }

    /// What the media layer learned about one recording.
    public struct Measured: Sendable, Equatable {
        /// The file name in the folder after repair. It can change, for
        /// example to `.m4a` when only the audio was saved.
        public var file: String
        /// Length of the repaired file. Nil when nothing in it plays.
        public var durationMs: Int64?
        /// Set when only audio was saved: the tracks of the new file. The
        /// recording then loses its video facts (size, codec).
        public var audioTracks: [AudioTrack]?

        public init(file: String, durationMs: Int64?, audioTracks: [AudioTrack]? = nil) {
            self.file = file
            self.durationMs = durationMs
            self.audioTracks = audioTracks
        }
    }

    /// Writes the missing end events and restores `session.json`.
    ///
    /// Each open recording ends at its start plus its measured length. One
    /// with no length ends at the last event of the log. The session ends at
    /// the latest of these ends and the last event. The events carry it all,
    /// so `SessionStore.rebuild` gives the same result later.
    @discardableResult
    public static func close(_ open: OpenSession, measured: [String: Measured]) throws -> SessionManifest {
        var sessionEnd = open.lastEventAt
        for var recording in open.openRecordings {
            let m = measured[recording.file]
            var replaces: String?
            if let m, m.file != recording.file {
                replaces = recording.file
                recording.file = m.file
            }
            if let tracks = m?.audioTracks {
                recording.audioTracks = tracks
                recording.widthPx = nil
                recording.heightPx = nil
                recording.codec = nil
            }
            let end: UTCStamp
            if let ms = m?.durationMs, ms > 0 {
                end = recording.startedAt.advanced(byMilliseconds: ms)
            } else {
                end = max(open.lastEventAt, recording.startedAt)
            }
            recording.endedAt = end
            if sessionEnd < end { sessionEnd = end }
            var event = SessionEvent(type: .recordingStopped, at: end, recording: recording, reason: reason)
            event.replaces = replaces
            try SessionStore.appendEvent(event, folder: open.folder)
        }
        try SessionStore.appendEvent(SessionEvent(type: .sessionEnded, at: sessionEnd, reason: reason),
                                     folder: open.folder)
        return try SessionStore.rebuild(folder: open.folder)
    }
}
