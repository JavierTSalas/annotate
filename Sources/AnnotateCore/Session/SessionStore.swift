import Foundation

/// One line of `events.jsonl`.
///
/// The log is append-only and reaches disk during the meeting. After a
/// crash, `SessionStore.rebuild` restores `session.json` from it.
public struct SessionEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case sessionStarted = "session_started"
        case recordingStarted = "recording_started"
        case recordingStopped = "recording_stopped"
        case moment
        case sessionEnded = "session_ended"
        case screenChanged = "screen_changed"
        /// The meeting facts changed. The event holds the whole `meeting`.
        case meeting
    }

    public var type: Kind
    public var at: UTCStamp
    /// The manifest header. Present on `session_started`.
    public var session: SessionManifest?
    /// Present on `recording_started` and `recording_stopped`.
    public var recording: Recording?
    /// Present on `moment`.
    public var moment: Moment?
    /// Present on `screen_changed`.
    public var screen: ScreenContext?
    /// Present on `meeting`.
    public var meeting: MeetingInfo?
    /// Why a recording or a session stopped, on `recording_stopped` and
    /// `session_ended`: for example `bar`, `menu`, `quit`, `meeting_offer`,
    /// `meeting_auto`. Absent when the caller gave none.
    public var reason: String?
    /// On a `recording_stopped` that crash recovery wrote: the file name the
    /// recording had before its repair changed it, for example from `.mp4`
    /// to `.m4a` when only the audio was saved.
    public var replaces: String?

    public init(type: Kind, at: UTCStamp, session: SessionManifest? = nil,
                recording: Recording? = nil, moment: Moment? = nil, screen: ScreenContext? = nil,
                meeting: MeetingInfo? = nil, reason: String? = nil) {
        self.reason = reason
        self.screen = screen
        self.meeting = meeting
        self.type = type
        self.at = at
        self.session = session
        self.recording = recording
        self.moment = moment
    }
}

public enum SessionError: Error, CustomStringConvertible, Equatable {
    case noEvents(String)
    case missingHeader(String)
    case noRecording
    case unreadable(String)

    public var description: String {
        switch self {
        case .noEvents(let path): return "No events in \(path)"
        case .missingHeader(let path): return "The first event in \(path) is not session_started"
        case .noRecording: return "No recording is running"
        case .unreadable(let what): return "Cannot read \(what)"
        }
    }
}

/// Writes one session folder.
///
/// The store is local first: every call leaves the folder readable. It is not
/// thread-safe. Use it from one queue or actor.
public final class SessionStore {
    public static let manifestName = "session.json"
    public static let eventsName = "events.jsonl"
    public static let markdownName = "SESSION.md"
    public static let transcriptName = "transcript.json"
    public static let transcriptMarkdownName = "transcript.md"
    public static let momentsDir = "moments"

    public let folder: URL
    public let anchor: ClockAnchor
    public private(set) var manifest: SessionManifest
    private var activeRecording: Int?
    private let fm = FileManager.default

    /// Creates the session folder inside `root`. `demo` is true only for the agent demo.
    public init(root: URL, anchor: ClockAnchor, title: String? = nil, app: AppInfo = .current,
                config: AnnotationEngine.Config = .init(), demo: Bool = false) throws {
        let id = SessionManifest.folderName(startedAt: anchor.utc, title: title)
        self.anchor = anchor
        self.folder = root.appendingPathComponent(id, isDirectory: true)
        self.manifest = SessionManifest(id: id, title: title, startedAt: anchor.utc, app: app,
                                        expiryMs: config.expiryMs, momentGapMs: config.momentGapMs)
        if demo { manifest.demo = true }
        try fm.createDirectory(at: pendingDir, withIntermediateDirectories: true)
        try append(SessionEvent(type: .sessionStarted, at: anchor.utc, session: manifest))
        try writeManifest()
    }

    private var momentsURL: URL { folder.appendingPathComponent(Self.momentsDir, isDirectory: true) }
    private var pendingDir: URL { momentsURL.appendingPathComponent(".pending", isDirectory: true) }

    /// Where the capture layer writes the frame for a `captureFrame` effect.
    public func pendingFrameURL(token: Int) -> URL {
        pendingDir.appendingPathComponent("\(token).png")
    }

    // MARK: Recording

    /// Registers a recording that starts now. Returns the file to write.
    @discardableResult
    public func recordingStarted(atMonotonicMs ms: Int64, ext: String = "mp4", widthPx: Int? = nil,
                                 heightPx: Int? = nil, codec: String? = nil,
                                 audioTracks: [AudioTrack] = []) throws -> URL {
        if activeRecording != nil { try recordingStopped(atMonotonicMs: ms) }
        let started = anchor.utc(atMonotonicMs: ms)
        let recording = Recording(file: Recording.fileName(startedAt: started, ext: ext), startedAt: started,
                                  widthPx: widthPx, heightPx: heightPx, codec: codec, audioTracks: audioTracks)
        manifest.recordings.append(recording)
        activeRecording = manifest.recordings.count - 1
        try append(SessionEvent(type: .recordingStarted, at: started, recording: recording))
        try writeManifest()
        return folder.appendingPathComponent(recording.file)
    }

    /// The reason that the next `recordingStopped` and `finish` write, when
    /// they get none. Set it just before the stop, for example from the code
    /// that handles a Stop button.
    public var stopReason: String?

    public func recordingStopped(atMonotonicMs ms: Int64, reason: String? = nil) throws {
        guard let index = activeRecording else { throw SessionError.noRecording }
        let ended = anchor.utc(atMonotonicMs: ms)
        manifest.recordings[index].endedAt = ended
        activeRecording = nil
        try append(SessionEvent(type: .recordingStopped, at: ended, recording: manifest.recordings[index],
                                reason: reason ?? stopReason))
        try writeManifest()
    }

    // MARK: Moments

    /// Saves a closed burst as a moment. Moves its frame to the UTC name.
    @discardableResult
    public func commit(_ draft: MomentDraft, screen: ScreenContext? = nil) throws -> Moment {
        var ended = anchor.utc(atMonotonicMs: draft.endedAtMs)
        while manifest.moments.contains(where: { $0.id == ended.fileName }) {
            ended = ended.advanced(byMilliseconds: 1)
        }
        let id = ended.fileName
        var moment = Moment(id: id, startedAt: anchor.utc(atMonotonicMs: draft.startedAtMs), endedAt: ended,
                            mode: draft.mode, strokes: draft.strokes,
                            screen: screen.flatMap { $0.isEmpty ? nil : $0 })
        if let index = activeRecording {
            let recording = manifest.recordings[index]
            moment.recording = recording.file
            moment.videoOffsetMs = ended.milliseconds(since: recording.startedAt)
        }
        let pending = pendingFrameURL(token: draft.frameToken)
        if fm.fileExists(atPath: pending.path) {
            let name = "\(Self.momentsDir)/\(id).png"
            try fm.moveItem(at: pending, to: folder.appendingPathComponent(name))
            moment.screenshot = name
        }
        discardPendingFrames(through: draft.frameToken)
        try AnnotateJSON.encoder().encode(moment)
            .write(to: momentsURL.appendingPathComponent("\(id).json"), options: .atomic)
        manifest.moments.append(moment)
        try append(SessionEvent(type: .moment, at: ended, moment: moment))
        try writeManifest()
        return moment
    }

    private func discardPendingFrames(through token: Int) {
        let files = (try? fm.contentsOfDirectory(at: pendingDir, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            if let n = Int(file.deletingPathExtension().lastPathComponent), n <= token {
                try? fm.removeItem(at: file)
            }
        }
    }

    // MARK: Screen

    /// Records that the app, window or page in front changed.
    public func screenChanged(_ screen: ScreenContext, atMonotonicMs ms: Int64) throws {
        guard !screen.isEmpty else { return }
        let at = anchor.utc(atMonotonicMs: ms)
        manifest.screens = (manifest.screens ?? []) + [ScreenChange(at: at, screen)]
        try append(SessionEvent(type: .screenChanged, at: at, screen: screen))
        try writeManifest()
    }

    // MARK: Meeting

    /// Stores the meeting facts. Call it again when they change, for
    /// example when the calendar title arrives or the call ends.
    public func setMeeting(_ meeting: MeetingInfo, atMonotonicMs ms: Int64) throws {
        manifest.meeting = meeting
        try append(SessionEvent(type: .meeting, at: anchor.utc(atMonotonicMs: ms), meeting: meeting))
        try writeManifest()
    }

    // MARK: Finish

    /// Ends the session and writes `session.json` and `SESSION.md`.
    @discardableResult
    public func finish(atMonotonicMs ms: Int64, reason: String? = nil) throws -> SessionManifest {
        let why = reason ?? stopReason
        if activeRecording != nil { try recordingStopped(atMonotonicMs: ms, reason: why) }
        let ended = anchor.utc(atMonotonicMs: ms)
        manifest.endedAt = ended
        try append(SessionEvent(type: .sessionEnded, at: ended, reason: why))
        try? fm.removeItem(at: pendingDir)
        try Self.write(manifest, transcript: [], to: folder)
        return manifest
    }

    private func writeManifest() throws {
        try AnnotateJSON.encoder().encode(manifest)
            .write(to: folder.appendingPathComponent(Self.manifestName), options: .atomic)
    }

    private func append(_ event: SessionEvent) throws {
        try Self.appendEvent(event, folder: folder)
    }

    /// Adds one line to `events.jsonl` and syncs it to disk. A log that a
    /// crash cut mid-line gets a line break first, so the new line decodes.
    public static func appendEvent(_ event: SessionEvent, folder: URL) throws {
        var line = try AnnotateJSON.encoder(pretty: false).encode(event)
        line.append(0x0A)
        let url = folder.appendingPathComponent(eventsName)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { _ = fm.createFile(atPath: url.path, contents: nil) }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { line.insert(0x0A, at: 0) }
            _ = try handle.seekToEnd()
        }
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    // MARK: Reading and repair

    public static func load(folder: URL) throws -> SessionManifest {
        let data = try Data(contentsOf: folder.appendingPathComponent(manifestName))
        return try AnnotateJSON.decoder().decode(SessionManifest.self, from: data)
    }

    public static func loadTranscript(folder: URL) throws -> [TranscriptSegment] {
        let url = folder.appendingPathComponent(transcriptName)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try AnnotateJSON.decoder().decode([TranscriptSegment].self, from: Data(contentsOf: url))
    }

    public static func readEvents(folder: URL) throws -> [SessionEvent] {
        let url = folder.appendingPathComponent(eventsName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw SessionError.unreadable(url.path)
        }
        let decoder = AnnotateJSON.decoder()
        // A crash can cut the last line. Lines that do not decode are skipped.
        return text.split(separator: "\n").compactMap {
            try? decoder.decode(SessionEvent.self, from: Data($0.utf8))
        }
    }

    /// Restores `session.json` and `SESSION.md` from `events.jsonl`.
    @discardableResult
    public static func rebuild(folder: URL) throws -> SessionManifest {
        let events = try readEvents(folder: folder)
        let path = folder.appendingPathComponent(eventsName).path
        guard let first = events.first else { throw SessionError.noEvents(path) }
        guard first.type == .sessionStarted, var manifest = first.session else {
            throw SessionError.missingHeader(path)
        }
        manifest.id = folder.lastPathComponent
        for event in events.dropFirst() {
            switch event.type {
            case .sessionStarted:
                break
            case .recordingStarted:
                if let r = event.recording { manifest.recordings.append(r) }
            case .recordingStopped:
                guard let r = event.recording else { break }
                let old = event.replaces ?? r.file
                if let i = manifest.recordings.firstIndex(where: { $0.file == r.file || $0.file == old }) {
                    manifest.recordings[i] = r
                }
                if old != r.file {
                    for i in manifest.moments.indices where manifest.moments[i].recording == old {
                        manifest.moments[i].recording = r.file
                    }
                }
            case .moment:
                if let m = event.moment { manifest.moments.append(m) }
            case .screenChanged:
                if let screen = event.screen {
                    manifest.screens = (manifest.screens ?? []) + [ScreenChange(at: event.at, screen)]
                }
            case .sessionEnded:
                manifest.endedAt = event.at
            case .meeting:
                if let m = event.meeting { manifest.meeting = m }
            }
        }
        // A session that crashed has no end event. Its last event is the best end time.
        if manifest.endedAt == nil { manifest.endedAt = events.last?.at }
        let transcript = (try? loadTranscript(folder: folder)) ?? []
        if !transcript.isEmpty {
            manifest.transcript = transcriptName
            for i in manifest.moments.indices {
                manifest.moments[i].saidAround = TranscriptMerger.saidAround(transcript, moment: manifest.moments[i])
            }
        }
        try write(manifest, transcript: transcript, to: folder)
        return manifest
    }

    /// Adds a transcript to a finished session and links it to the moments.
    @discardableResult
    public static func attachTranscript(_ segments: [TranscriptSegment], folder: URL) throws -> SessionManifest {
        var manifest = try load(folder: folder)
        let sorted = segments.sorted { $0.startedAt < $1.startedAt }
        try AnnotateJSON.encoder().encode(sorted)
            .write(to: folder.appendingPathComponent(transcriptName), options: .atomic)
        try Data(SessionMarkdown.renderTranscript(sorted).utf8)
            .write(to: folder.appendingPathComponent(transcriptMarkdownName), options: .atomic)
        manifest.transcript = transcriptName
        for i in manifest.moments.indices {
            manifest.moments[i].saidAround = TranscriptMerger.saidAround(sorted, moment: manifest.moments[i])
        }
        try write(manifest, transcript: sorted, to: folder)
        return manifest
    }

    /// Stores meeting facts in a finished session, for example invitees
    /// that the calendar gave after the stop.
    @discardableResult
    public static func attachMeeting(_ meeting: MeetingInfo, folder: URL) throws -> SessionManifest {
        var manifest = try load(folder: folder)
        manifest.meeting = meeting
        let line = SessionEvent(type: .meeting, at: manifest.endedAt ?? manifest.startedAt, meeting: meeting)
        var data = try AnnotateJSON.encoder(pretty: false).encode(line)
        data.append(0x0A)
        let url = folder.appendingPathComponent(eventsName)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: data)
        }
        try write(manifest, transcript: (try? loadTranscript(folder: folder)) ?? [], to: folder)
        return manifest
    }

    /// Gives a finished session the name that a person typed. It wins over every other name.
    @discardableResult
    public static func rename(folder: URL, to title: String) throws -> SessionManifest {
        var manifest = try load(folder: folder)
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        manifest.title = name.isEmpty ? nil : String(name.prefix(200))
        if manifest.meeting != nil { manifest.meeting?.title = manifest.title }
        try write(manifest, transcript: (try? loadTranscript(folder: folder)) ?? [], to: folder)
        return manifest
    }

    private static func write(_ manifest: SessionManifest, transcript: [TranscriptSegment], to folder: URL) throws {
        try AnnotateJSON.encoder().encode(manifest)
            .write(to: folder.appendingPathComponent(manifestName), options: .atomic)
        try Data(SessionMarkdown.render(manifest, transcript: transcript).utf8)
            .write(to: folder.appendingPathComponent(markdownName), options: .atomic)
        let decoder = AnnotateJSON.decoder(), encoder = AnnotateJSON.encoder()
        for moment in manifest.moments {
            let url = folder.appendingPathComponent("\(momentsDir)/\(moment.id).json")
            if let old = try? decoder.decode(Moment.self, from: Data(contentsOf: url)), old == moment { continue }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try encoder.encode(moment).write(to: url, options: .atomic)
        }
        // The review page shows the same data. A page that cannot be written
        // must not fail the session, so the error is dropped.
        _ = try? ReviewPage.render(folder: folder)
    }
}
