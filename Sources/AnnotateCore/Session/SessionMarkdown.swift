import Foundation

/// Renders `SESSION.md`: the whole session as text.
///
/// An agent cannot watch the video. This file gives it the timeline, the
/// place of each drawing and the words spoken around it, with links to the
/// screenshots.
public enum SessionMarkdown {
    public static func render(_ m: SessionManifest, transcript: [TranscriptSegment] = []) -> String {
        var out: [String] = []
        out.append("# \(m.title ?? "Annotate session")")
        out.append("")
        out.append("- Session: `\(m.id)`")
        out.append("- Started: \(m.startedAt.rfc3339)")
        if let ended = m.endedAt {
            out.append("- Ended: \(ended.rfc3339) (\(clock(ended.milliseconds(since: m.startedAt))))")
        }
        for r in m.recordings {
            let length = r.durationMs.map { ", length \(clock($0))" } ?? ", not finished"
            out.append("- Recording: `\(r.file)` (starts \(r.startedAt.rfc3339)\(length))")
            for (i, p) in (r.parts ?? []).enumerated() {
                out.append("  - Part \(i + 1): video \(clock(p.offsetMs)) to \(clock(p.offsetMs + p.durationMs)), "
                           + "recorded \(p.startedAt.rfc3339) in session `\(p.session)`")
            }
        }
        if let from = m.combinedFrom, !from.isEmpty {
            out.append("- Combined from \(from.count) sessions: " + from.map { "`\($0.id)`" }.joined(separator: ", "))
        }
        if let meeting = m.meeting { out.append(contentsOf: meetingLines(meeting)) }
        out.append("- Moments: \(m.moments.count)")
        out.append("- Transcript: \(m.transcript.map { "`\($0)`" } ?? "not available")")
        out.append("")
        if m.recordings.contains(where: { $0.parts != nil }) {
            out.append("All times are UTC. The recording joins several parts with no gap between them. "
                       + "The video offset of a moment equals the offset of its part plus its time minus the start of the part.")
        } else {
            out.append("All times are UTC. The video offset of a moment equals its time minus the start of the recording.")
        }
        out.append("")
        out.append("## Moments")
        out.append("")
        if m.moments.isEmpty { out.append("No moments were captured."); out.append("") }
        for (i, moment) in m.moments.enumerated() {
            var title = "### \(i + 1). \(shortTime(moment.endedAt))"
            if let offset = moment.videoOffsetMs { title += " · video \(clock(offset))" }
            out.append(title)
            out.append("")
            if let shot = moment.screenshot {
                out.append("![Moment \(i + 1)](\(shot.replacingOccurrences(of: " ", with: "%20")))")
                out.append("")
            }
            out.append("- Time: \(moment.endedAt.rfc3339). Drawing began at \(moment.startedAt.rfc3339).")
            if let offset = moment.videoOffsetMs, let file = moment.recording {
                out.append("- Video offset: \(clock(offset, milliseconds: true)) (\(offset) ms) in `\(file)`")
            }
            if let screen = moment.screen, !screen.isEmpty {
                out.append("- On screen: \(screen.summary)")
            }
            out.append("- Mode: \(moment.mode.rawValue)")
            out.append("- Ink: \(describeInk(moment.strokes))")
            if let said = moment.saidAround {
                if said.isEmpty {
                    out.append("- Said around this moment: nothing")
                } else {
                    out.append("- Said around this moment:")
                    for s in said { out.append("  - [\(shortTime(s.startedAt))] \(s.speaker.rawValue): \(s.text)\(TranscriptFixer.mark(s))") }
                }
            }
            out.append("")
        }
        if let screens = m.screens, !screens.isEmpty {
            out.append("## Screens")
            out.append("")
            out.append("What was in front, each time it changed.")
            out.append("")
            for change in screens {
                out.append("- [\(shortTime(change.at))] \(change.screen.summary)")
            }
            out.append("")
        }
        if !transcript.isEmpty {
            out.append("## Transcript")
            out.append("")
            out.append(TranscriptFixer.caution)
            out.append("")
            out.append(renderTranscript(transcript))
        }
        return out.joined(separator: "\n")
    }

    /// One line per segment: `[04:52:05Z +00:03:06] me: text`.
    public static func renderTranscript(_ segments: [TranscriptSegment]) -> String {
        segments.map { "[\(shortTime($0.startedAt)) +\(clock($0.offsetMs))] \($0.speaker.rawValue): \($0.text)\(TranscriptFixer.mark($0))" }
            .joined(separator: "\n") + "\n"
    }

    /// `3 strokes in the top right (x 61-83%, y 22-37%)`
    public static func describeInk(_ strokes: [Stroke]) -> String {
        let boxes = strokes.filter { !$0.points.isEmpty }.map(\.bbox)
        guard let first = boxes.first else { return "none" }
        let box = boxes.dropFirst().reduce(first) {
            [min($0[0], $1[0]), min($0[1], $1[1]), max($0[2], $1[2]), max($0[3], $1[3])]
        }
        let (cx, cy) = ((box[0] + box[2]) / 2, (box[1] + box[3]) / 2)
        let column = cx < 1.0 / 3 ? "left" : cx > 2.0 / 3 ? "right" : "center"
        let row = cy < 1.0 / 3 ? "top" : cy > 2.0 / 3 ? "bottom" : "middle"
        let place = row == "middle" && column == "center" ? "center" : "\(row) \(column)"
        func pct(_ v: Double) -> Int { Int((v * 100).rounded()) }
        let count = strokes.count == 1 ? "1 stroke" : "\(strokes.count) strokes"
        return "\(count) in the \(place) (x \(pct(box[0]))-\(pct(box[2]))%, y \(pct(box[1]))-\(pct(box[3]))%)"
    }

    /// `00:03:14` or `00:03:14.360`
    public static func clock(_ ms: Int64, milliseconds: Bool = false) -> String {
        let total = max(0, ms)
        let (h, m, s, r) = (total / 3_600_000, total / 60_000 % 60, total / 1000 % 60, total % 1000)
        func pad(_ v: Int64, _ w: Int) -> String {
            let t = String(v)
            return String(repeating: "0", count: max(0, w - t.count)) + t
        }
        return "\(pad(h, 2)):\(pad(m, 2)):\(pad(s, 2))" + (milliseconds ? ".\(pad(r, 3))" : "")
    }

    /// `04:52:13Z`
    static func shortTime(_ stamp: UTCStamp) -> String {
        let text = stamp.rfc3339
        return String(text.dropFirst(11).prefix(8)) + "Z"
    }

    static func meetingLines(_ meeting: MeetingInfo) -> [String] {
        var line = "- Meeting: \(meeting.providerName)"
        if let t = meeting.title { line += ", \"\(t)\"" }
        if let c = meeting.code { line += ", code `\(c)`" }
        var out = [line]
        if !meeting.participants.isEmpty {
            let names = meeting.participants.map { p -> String in
                var s = p.label
                if p.organizer == true { s += " (organizer)" }
                return s
            }
            let source = meeting.participants.allSatisfy { $0.source == .calendar } ? "Invitees" : "Participants"
            out.append("- \(source): \(names.joined(separator: ", "))")
        }
        return out
    }
}
