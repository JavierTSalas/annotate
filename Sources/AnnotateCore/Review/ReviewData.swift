import Foundation

/// The data of the meeting review page, derived from `session.json` and
/// `transcript.json`.
///
/// Every time on the page is milliseconds from one base: the start of the
/// first recording, or the start of the session when it has no recording.
/// For the first recording a page time is the position in the video.
public struct ReviewData: Codable, Sendable, Equatable {
    public struct Session: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var startedAt: UTCStamp
        public var endedAt: UTCStamp?
    }

    public struct Video: Codable, Sendable, Equatable {
        /// File name inside the session folder.
        public var file: String
        public var startedAt: UTCStamp
        public var widthPx: Int?
        public var heightPx: Int?
        /// Track that the page plays. The mix, track 1 in the standard layout.
        public var audioTrack: Int?
    }

    public struct Segment: Codable, Sendable, Equatable {
        public var speaker: Speaker
        public var atMs: Int64
        public var endMs: Int64
        public var text: String
    }

    public struct TalkShare: Codable, Sendable, Equatable {
        public var speaker: Speaker
        public var talkMs: Int64
        /// Share of all talk time, 0 to 1.
        public var share: Double
    }

    /// The meeting of the session, from `session.json`. Calendar invitees are
    /// people who were invited, not people who attended.
    public struct Meeting: Codable, Sendable, Equatable {
        public struct Invitee: Codable, Sendable, Equatable {
            /// Name, else email.
            public var label: String
            public var organizer: Bool
            /// Calendar response, for example `accepted`.
            public var response: String?
        }

        /// `Google Meet`
        public var providerName: String
        public var title: String?
        /// `abc-defg-hij`
        public var code: String?
        public var invited: [Invitee]

        init(_ m: MeetingInfo) {
            providerName = m.providerName
            title = m.title
            code = m.code
            invited = m.participants.filter { $0.isSelf != true }.map {
                Invitee(label: $0.label, organizer: $0.organizer ?? false, response: $0.response)
            }
        }
    }

    public struct Moment: Codable, Sendable, Equatable {
        public var id: String
        public var index: Int
        /// The last pen-up: the instant of the screenshot.
        public var atMs: Int64
        /// The first pen-down.
        public var startMs: Int64
        public var endedAt: UTCStamp
        public var screenshot: String?
        public var mode: CanvasMode
        /// `3 strokes in the top right (x 58-83%, y 22-40%)`
        public var ink: String
        /// Union of the stroke boxes, `[min_x, min_y, max_x, max_y]` as fractions.
        public var inkBox: [Double]?
        public var saidAround: [Segment]
        /// The moment as Markdown, for an agent.
        public var markdown: String
    }

    public var schemaVersion: Int
    public var generatedBy: String
    public var session: Session
    /// Absent when no meeting was detected.
    public var meeting: Meeting?
    /// Absent when the session has no recording. The page then shows moments only.
    public var video: Video?
    /// The UTC time of page time 0.
    public var baseAt: UTCStamp
    /// Length of the timeline. Nil when it is not known: the page then uses the video.
    public var durationMs: Int64?
    public var hasTranscript: Bool
    public var segments: [Segment]
    public var talk: [TalkShare]
    public var moments: [Moment]

    public static let speakers: [Speaker] = [.me, .others]

    public static func build(manifest m: SessionManifest, transcript: [TranscriptSegment]) -> ReviewData {
        let recording = m.recordings.first
        let base = recording?.startedAt ?? m.startedAt
        func ms(_ s: UTCStamp) -> Int64 { recording?.offsetMs(at: s) ?? s.milliseconds(since: base) }

        let segments = transcript
            .map { Segment(speaker: $0.speaker, atMs: ms($0.startedAt), endMs: ms($0.endedAt), text: $0.text) }
            .sorted { $0.atMs < $1.atMs }

        var talkMs: [Speaker: Int64] = [:]
        for s in segments { talkMs[s.speaker, default: 0] += max(0, s.endMs - s.atMs) }
        let totalTalk = talkMs.values.reduce(0, +)
        let talk = speakers.map { sp in
            TalkShare(speaker: sp, talkMs: talkMs[sp] ?? 0,
                      share: totalTalk > 0 ? Double(talkMs[sp] ?? 0) / Double(totalTalk) : 0)
        }

        let title = m.title ?? "Session \(m.startedAt.rfc3339)"
        let moments = m.moments.enumerated().map { i, mo -> Moment in
            let at: Int64
            if let rec = recording, mo.recording == rec.file, let off = mo.videoOffsetMs { at = off } else { at = ms(mo.endedAt) }
            let start = at - mo.endedAt.milliseconds(since: mo.startedAt)
            let said = (mo.saidAround ?? []).map {
                Segment(speaker: $0.speaker, atMs: ms($0.startedAt), endMs: ms($0.endedAt), text: $0.text)
            }
            return Moment(id: mo.id, index: i + 1, atMs: at, startMs: start, endedAt: mo.endedAt,
                          screenshot: mo.screenshot, mode: mo.mode, ink: SessionMarkdown.describeInk(mo.strokes),
                          inkBox: inkBox(mo.strokes), saidAround: said,
                          markdown: markdown(mo, index: i + 1, atMs: at, said: said, title: title, recording: recording))
        }

        var duration: Int64? = recording?.durationMs
        if duration == nil, recording == nil, let end = m.endedAt { duration = ms(end) }
        if recording == nil {
            let last = max(segments.map(\.endMs).max() ?? 0, moments.map(\.atMs).max() ?? 0)
            duration = max(duration ?? 0, last)
        }

        return ReviewData(
            schemaVersion: 1,
            generatedBy: "Annotate \(AnnotateVersion.current)",
            session: Session(id: m.id, title: title, startedAt: m.startedAt, endedAt: m.endedAt),
            meeting: m.meeting.map(Meeting.init),
            video: recording.map {
                Video(file: $0.file, startedAt: $0.startedAt, widthPx: $0.widthPx, heightPx: $0.heightPx,
                      audioTrack: $0.audioTrack(.mix)?.index)
            },
            baseAt: base, durationMs: duration, hasTranscript: !transcript.isEmpty,
            segments: segments, talk: talk, moments: moments)
    }

    static func inkBox(_ strokes: [Stroke]) -> [Double]? {
        let boxes = strokes.filter { !$0.points.isEmpty }.map(\.bbox)
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first) {
            [min($0[0], $1[0]), min($0[1], $1[1]), max($0[2], $1[2]), max($0[3], $1[3])]
        }
    }

    static func markdown(_ mo: AnnotateCore.Moment, index: Int, atMs: Int64, said: [Segment],
                         title: String, recording: Recording?) -> String {
        var lines = ["### Moment \(index) · \(SessionMarkdown.clock(atMs)) · \(title)", ""]
        lines.append("- Time: \(mo.endedAt.rfc3339). Drawing began at \(mo.startedAt.rfc3339).")
        if let rec = recording, mo.recording == rec.file {
            lines.append("- Video: \(SessionMarkdown.clock(atMs, milliseconds: true)) in `\(rec.file)`")
        }
        lines.append("- Ink: \(SessionMarkdown.describeInk(mo.strokes)), mode \(mo.mode.rawValue)")
        if let shot = mo.screenshot { lines.append("- Screenshot: `\(shot)`") }
        if !said.isEmpty {
            lines.append("- Said around this moment:")
            lines += said.map { "  - [\(SessionMarkdown.clock($0.atMs))] \($0.speaker.rawValue): \($0.text)" }
        }
        return lines.joined(separator: "\n")
    }

    /// The JSON text, safe to put inside a `<script>` element.
    public func json() throws -> String {
        let text = String(decoding: try AnnotateJSON.encoder(pretty: false).encode(self), as: UTF8.self)
        return ReviewData.scriptSafe(text)
    }

    /// Escapes `<` so that no `</script>` or `<!--` can close the element.
    static func scriptSafe(_ json: String) -> String {
        json.replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
