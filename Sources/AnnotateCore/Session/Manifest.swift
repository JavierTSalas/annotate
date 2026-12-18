import Foundation

/// JSON settings shared by every file that Annotate writes.
///
/// Keys are snake_case. Output is sorted and pretty-printed, so files diff
/// cleanly and read well for people and for agents.
public enum AnnotateJSON {
    public static func encoder(pretty: Bool = true) -> JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                                    : [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }
}

public enum Speaker: String, Codable, Sendable {
    /// The local microphone.
    case me
    /// System audio: the other people in the meeting.
    case others
}

/// One correction of a transcript line: a misheard word and what was meant.
public struct TranscriptFix: Codable, Sendable, Equatable {
    /// The words that the recognizer wrote.
    public var from: String
    /// The words that were meant.
    public var to: String
    /// The dictionary term behind the fix, when there is one.
    public var term: String?
    /// Who fixed it: `me`, `dictionary`, or the name of an agent.
    public var by: String?
    public var at: UTCStamp

    public init(from: String, to: String, term: String? = nil, by: String? = nil, at: UTCStamp) {
        self.from = from
        self.to = to
        self.term = term
        self.by = by
        self.at = at
    }
}

public struct TranscriptSegment: Codable, Sendable, Equatable {
    public var speaker: Speaker
    public var startedAt: UTCStamp
    public var endedAt: UTCStamp
    /// Milliseconds from the start of the recording.
    public var offsetMs: Int64
    public var text: String
    /// The text as the recognizer wrote it. Present only when the line has a fix,
    /// so that every fix can be undone.
    public var originalText: String?
    /// The fixes of this line, oldest first.
    public var fixes: [TranscriptFix]?

    public init(speaker: Speaker, startedAt: UTCStamp, endedAt: UTCStamp, offsetMs: Int64, text: String,
                originalText: String? = nil, fixes: [TranscriptFix]? = nil) {
        self.speaker = speaker
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.offsetMs = offsetMs
        self.text = text
        self.originalText = originalText
        self.fixes = fixes
    }

    /// True when a person, the dictionary or an agent corrected a word of the line.
    public var isFixed: Bool { !(fixes ?? []).isEmpty }
}

public struct AudioTrack: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable {
        /// System audio and microphone together. Players that play only the
        /// first audio track, the review page and the Drive preview use it.
        case mix
        /// System audio: the other people in the meeting.
        case system
        /// The local microphone.
        case microphone
        /// The meeting app alone (Google Meet in a browser, Zoom, Teams).
        /// Optional track after the standard three. Its audio is also in
        /// `system`; the transcript prefers it for `others` when present.
        case meeting
    }

    /// Position of the track in the file, from 1.
    public var index: Int
    public var source: Source
    /// The speaker for the transcript. Nil for the mix.
    public var speaker: Speaker?

    public init(index: Int, source: Source, speaker: Speaker? = nil) {
        self.index = index
        self.source = source
        self.speaker = speaker ?? AudioTrack.defaultSpeaker(for: source)
    }

    public static func defaultSpeaker(for source: Source) -> Speaker? {
        switch source {
        case .mix: return nil
        case .system: return .others
        case .microphone: return .me
        case .meeting: return .others
        }
    }

    /// The standard layout of a recording: mix first, then one track for each side.
    public static let standard: [AudioTrack] = [
        AudioTrack(index: 1, source: .mix),
        AudioTrack(index: 2, source: .system),
        AudioTrack(index: 3, source: .microphone),
    ]
}

public struct Recording: Codable, Sendable, Equatable {
    /// File name inside the session folder. It contains `startedAt`.
    public var file: String
    /// UTC time of the first video frame.
    public var startedAt: UTCStamp
    public var endedAt: UTCStamp?
    public var widthPx: Int?
    public var heightPx: Int?
    public var codec: String?
    public var audioTracks: [AudioTrack]
    /// Set when the file joins the recordings of several sessions: the
    /// stretches of the file, in file order. The time between two parts is
    /// not in the file. Nil for a recording made in one piece.
    public var parts: [RecordingPart]?

    enum CodingKeys: String, CodingKey {
        case file, startedAt, endedAt, widthPx, heightPx, codec, audioTracks, parts
    }

    /// A reader must not fail on an audio track that it does not know. A
    /// newer writer can add a source, as it did with `meeting`. An unknown
    /// track is left out, and the other tracks stay usable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        file = try c.decode(String.self, forKey: .file)
        startedAt = try c.decode(UTCStamp.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(UTCStamp.self, forKey: .endedAt)
        widthPx = try c.decodeIfPresent(Int.self, forKey: .widthPx)
        heightPx = try c.decodeIfPresent(Int.self, forKey: .heightPx)
        codec = try c.decodeIfPresent(String.self, forKey: .codec)
        let tracks = try c.decodeIfPresent([LossyAudioTrack].self, forKey: .audioTracks) ?? []
        audioTracks = tracks.compactMap(\.track)
        parts = try c.decodeIfPresent([RecordingPart].self, forKey: .parts)
    }

    private struct LossyAudioTrack: Decodable {
        let track: AudioTrack?
        init(from decoder: Decoder) throws { track = try? AudioTrack(from: decoder) }
    }

    /// The track for a source, if the recording has one.
    public func audioTrack(_ source: AudioTrack.Source) -> AudioTrack? {
        audioTracks.first { $0.source == source }
    }

    public init(file: String, startedAt: UTCStamp, endedAt: UTCStamp? = nil, widthPx: Int? = nil,
                heightPx: Int? = nil, codec: String? = nil, audioTracks: [AudioTrack] = [],
                parts: [RecordingPart]? = nil) {
        self.parts = parts
        self.file = file
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.codec = codec
        self.audioTracks = audioTracks
    }

    /// The length of the file. A joined file has no gaps, so it is the sum of its parts.
    public var durationMs: Int64? {
        if let last = parts?.last { return last.offsetMs + last.durationMs }
        return endedAt.map { $0.milliseconds(since: startedAt) }
    }

    /// The position in the file of a moment in time.
    ///
    /// A recording in one piece gives the time since its start. A joined
    /// recording maps the time into its part. A time between two parts
    /// goes to the start of the next part: that is where playback resumes.
    public func offsetMs(at stamp: UTCStamp) -> Int64 {
        guard let parts, let first = parts.first else { return stamp.milliseconds(since: startedAt) }
        if stamp < first.startedAt { return first.offsetMs + stamp.milliseconds(since: first.startedAt) }
        for (i, part) in parts.enumerated() {
            let into = stamp.milliseconds(since: part.startedAt)
            if into <= part.durationMs { return part.offsetMs + into }
            if i + 1 < parts.count, stamp < parts[i + 1].startedAt { return parts[i + 1].offsetMs }
        }
        let last = parts[parts.count - 1]
        return last.offsetMs + stamp.milliseconds(since: last.startedAt)
    }

    /// The moment in time that plays at a position in the file. The inverse of `offsetMs(at:)`.
    public func stamp(atOffsetMs ms: Int64) -> UTCStamp {
        guard let parts, !parts.isEmpty else { return startedAt.advanced(byMilliseconds: ms) }
        let part = parts.last { $0.offsetMs <= ms } ?? parts[0]
        return part.startedAt.advanced(byMilliseconds: ms - part.offsetMs)
    }

    public static func fileName(startedAt: UTCStamp, ext: String = "mp4") -> String {
        "recording_\(startedAt.fileName).\(ext)"
    }
}

/// One stretch of a joined recording: a recording of an earlier session.
public struct RecordingPart: Codable, Sendable, Equatable {
    /// The session that recorded it.
    public var session: String
    /// Its file name in that session.
    public var file: String
    /// UTC time of its first frame.
    public var startedAt: UTCStamp
    /// Where it starts in the joined file.
    public var offsetMs: Int64
    /// Its length in the joined file.
    public var durationMs: Int64

    public init(session: String, file: String, startedAt: UTCStamp, offsetMs: Int64, durationMs: Int64) {
        self.session = session
        self.file = file
        self.startedAt = startedAt
        self.offsetMs = offsetMs
        self.durationMs = durationMs
    }

    public var endedAt: UTCStamp { startedAt.advanced(byMilliseconds: durationMs) }
}

public struct Moment: Codable, Sendable, Equatable, Identifiable {
    /// The UTC time of the last pen-up, in the file-name spelling.
    public var id: String
    /// First pen-down of the burst.
    public var startedAt: UTCStamp
    /// Last pen-up of the burst. The screenshot shows this instant.
    public var endedAt: UTCStamp
    /// The recording that was running, if any.
    public var recording: String?
    /// `endedAt` minus the start of that recording.
    public var videoOffsetMs: Int64?
    /// Path of the screenshot inside the session folder.
    public var screenshot: String?
    public var mode: CanvasMode
    public var strokes: [Stroke]
    /// Words spoken around the moment. Filled after transcription.
    public var saidAround: [TranscriptSegment]?
    /// The app, window and page in front at the last pen-up.
    public var screen: ScreenContext?

    public init(id: String, startedAt: UTCStamp, endedAt: UTCStamp, recording: String? = nil,
                videoOffsetMs: Int64? = nil, screenshot: String? = nil, mode: CanvasMode,
                strokes: [Stroke], saidAround: [TranscriptSegment]? = nil, screen: ScreenContext? = nil) {
        self.screen = screen
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.recording = recording
        self.videoOffsetMs = videoOffsetMs
        self.screenshot = screenshot
        self.mode = mode
        self.strokes = strokes
        self.saidAround = saidAround
    }
}

public struct AppInfo: Codable, Sendable, Equatable {
    public var name: String
    public var version: String
    public var platform: String

    public init(name: String = "Annotate", version: String, platform: String) {
        self.name = name
        self.version = version
        self.platform = platform
    }

    public static var current: AppInfo {
        #if os(macOS)
        let platform = "macos"
        #elseif os(Windows)
        let platform = "windows"
        #else
        let platform = "linux"
        #endif
        return AppInfo(version: AnnotateVersion.current, platform: platform)
    }
}

public enum AnnotateVersion {
    public static let current = "0.1.0"
    public static let schema = 1
}

/// `session.json`: the index of one session folder.
public struct SessionManifest: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    /// The folder name.
    public var id: String
    public var title: String?
    public var startedAt: UTCStamp
    public var endedAt: UTCStamp?
    public var app: AppInfo
    public var expiryMs: Int64
    public var momentGapMs: Int64
    public var recordings: [Recording]
    public var moments: [Moment]
    /// Path of `transcript.json` inside the session folder, when it exists.
    public var transcript: String?
    /// What was in front of the person over time. Nil in older sessions.
    public var screens: [ScreenChange]?
    /// The meeting that the session recorded: provider, title, code,
    /// invitees. Absent when no meeting was detected.
    public var meeting: MeetingInfo?
    /// True for the agent demo. A demo never syncs, never counts in storage and
    /// teaches the dictionary only through its agent. Absent in every real session.
    public var demo: Bool?
    /// The sessions that were combined into this one, oldest first. Absent
    /// in a session that was recorded in one piece.
    public var combinedFrom: [CombinedSession]?

    public init(schemaVersion: Int = AnnotateVersion.schema, id: String, title: String? = nil,
                startedAt: UTCStamp, endedAt: UTCStamp? = nil, app: AppInfo = .current,
                expiryMs: Int64 = 60_000, momentGapMs: Int64 = 2_500,
                recordings: [Recording] = [], moments: [Moment] = [], transcript: String? = nil,
                meeting: MeetingInfo? = nil) {
        self.meeting = meeting
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.app = app
        self.expiryMs = expiryMs
        self.momentGapMs = momentGapMs
        self.recordings = recordings
        self.moments = moments
        self.transcript = transcript
    }

    /// The position on the playback timeline of a moment in time: in the
    /// first recording, else since the start of the session.
    public func timelineMs(at stamp: UTCStamp) -> Int64 {
        recordings.first.map { $0.offsetMs(at: stamp) } ?? stamp.milliseconds(since: startedAt)
    }

    /// `2026-12-17T04-48-59Z weekly-sync`
    public static func folderName(startedAt: UTCStamp, title: String?) -> String {
        let slug = (title ?? "").lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { out, ch in
                if ch == "-", out.last == "-" || out.isEmpty { return }
                out.append(ch)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? startedAt.folderName : "\(startedAt.folderName) \(slug.prefix(48))"
    }
}

/// A session that was combined into another one.
public struct CombinedSession: Codable, Sendable, Equatable {
    /// Its folder name before the combine.
    public var id: String
    public var title: String?
    public var startedAt: UTCStamp
    public var endedAt: UTCStamp?

    public init(id: String, title: String? = nil, startedAt: UTCStamp, endedAt: UTCStamp? = nil) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}
