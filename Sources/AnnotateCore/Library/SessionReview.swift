import Foundation

/// Everything the review view of one session needs, computed once when the
/// session opens: the playback timeline, speaker lanes, talk share, moment
/// markers, and fast lookups from a playback time to a transcript line.
///
/// All positions are milliseconds from the start of the first recording.
/// A session with no recording uses the session start instead.
public struct SessionReview: Sendable {
    /// A stretch of talk of one speaker on the timeline.
    public struct TalkSpan: Sendable, Equatable {
        public var startMs: Int64
        public var endMs: Int64
    }

    public struct Marker: Sendable, Equatable, Identifiable {
        public var id: String { moment.id }
        /// 1-based number in time order.
        public var number: Int
        public var moment: Moment
        public var positionMs: Int64
        /// Path of the screenshot, when the file exists.
        public var screenshot: URL?
        public var saidAround: [TranscriptSegment]
    }

    public let folder: URL
    public let manifest: SessionManifest
    public let transcript: [TranscriptSegment]
    /// The recording that plays. Nil when the session has none on disk.
    public let recording: Recording?
    public let recordingURL: URL?
    public let timeBase: UTCStamp
    /// The length of the timeline.
    public let durationMs: Int64
    public let lanes: [Speaker: [TalkSpan]]
    public let markers: [Marker]
    /// Start of each transcript line, for binary search.
    private let lineStarts: [Int64]
    private let lowerLines: [String]

    /// Two talk segments of one speaker closer than this join into one span.
    public static let laneJoinGapMs: Int64 = 1_500

    public init(folder: URL) throws {
        let manifest = try SessionStore.load(folder: folder)
        let transcript = (try? SessionStore.loadTranscript(folder: folder)) ?? []
        self.init(folder: folder, manifest: manifest, transcript: transcript)
    }

    public init(folder: URL, manifest: SessionManifest, transcript: [TranscriptSegment]) {
        self.folder = folder
        self.manifest = manifest
        self.transcript = transcript
        let fm = FileManager.default
        let playable = manifest.recordings.first { fm.fileExists(atPath: folder.appendingPathComponent($0.file).path) }
        recording = playable ?? manifest.recordings.first
        recordingURL = playable.map { folder.appendingPathComponent($0.file) }
        let base = recording?.startedAt ?? manifest.startedAt
        timeBase = base

        let playing = recording
        func position(_ stamp: UTCStamp) -> Int64 { playing?.offsetMs(at: stamp) ?? stamp.milliseconds(since: base) }

        var markers: [Marker] = []
        for (i, m) in manifest.moments.enumerated() {
            let pos = (m.recording == recording?.file ? m.videoOffsetMs : nil) ?? position(m.endedAt)
            let shot = m.screenshot.map { folder.appendingPathComponent($0) }
                .flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            let said = m.saidAround ?? transcript.filter {
                $0.endedAt >= m.startedAt.advanced(byMilliseconds: -20_000)
                    && $0.startedAt <= m.endedAt.advanced(byMilliseconds: 5_000)
            }
            markers.append(Marker(number: i + 1, moment: m, positionMs: pos, screenshot: shot, saidAround: said))
        }
        self.markers = markers

        var lanes: [Speaker: [TalkSpan]] = [:]
        for s in transcript {
            let start = s.offsetMs
            let end = max(start, start + s.endedAt.milliseconds(since: s.startedAt))
            var spans = lanes[s.speaker] ?? []
            if let last = spans.last, start - last.endMs <= Self.laneJoinGapMs {
                spans[spans.count - 1].endMs = max(last.endMs, end)
            } else {
                spans.append(TalkSpan(startMs: start, endMs: end))
            }
            lanes[s.speaker] = spans
        }
        self.lanes = lanes
        lineStarts = transcript.map(\.offsetMs)
        lowerLines = transcript.map { $0.text.lowercased() }

        let recordingMs = recording?.durationMs ?? 0
        let sessionMs = manifest.endedAt.map(position) ?? 0
        let lastLine = transcript.map { $0.offsetMs + $0.endedAt.milliseconds(since: $0.startedAt) }.max() ?? 0
        let lastMarker = markers.map(\.positionMs).max() ?? 0
        durationMs = max(recordingMs > 0 ? recordingMs : max(sessionMs, lastLine, lastMarker), 1)
    }

    /// The share of talk time of each speaker, from 0 to 1. Empty with no transcript.
    public var talkShare: [Speaker: Double] {
        var totals: [Speaker: Int64] = [:]
        for s in transcript {
            totals[s.speaker, default: 0] += max(0, s.endedAt.milliseconds(since: s.startedAt))
        }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [:] }
        return totals.mapValues { Double($0) / Double(sum) }
    }

    /// The transcript line that plays at `ms`: the last line that started at
    /// or before it. Nil before the first line.
    public func lineIndex(atMs ms: Int64) -> Int? {
        var lo = 0, hi = lineStarts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lineStarts[mid] <= ms { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    /// The marker nearest to `ms` within `toleranceMs`.
    public func marker(nearMs ms: Int64, toleranceMs: Int64) -> Marker? {
        markers.min { abs($0.positionMs - ms) < abs($1.positionMs - ms) }
            .flatMap { abs($0.positionMs - ms) <= toleranceMs ? $0 : nil }
    }

    /// Indexes of transcript lines that contain every word of the query.
    public func search(_ query: String) -> [Int] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return lowerLines.indices.filter { i in words.allSatisfy { lowerLines[i].contains($0) } }
    }

    /// Who spoke, in the words the person sees.
    public static func label(_ speaker: Speaker) -> String {
        switch speaker {
        case .me: return "Me"
        case .others: return "Others"
        }
    }

    // MARK: Text for an agent

    /// One moment as Markdown, with its screenshot path and the words around it.
    public func markdown(for marker: Marker) -> String {
        let m = marker.moment
        var out = ["## \(manifest.title ?? manifest.id) · moment \(marker.number) at \(SessionMarkdown.clock(marker.positionMs))", ""]
        if let shot = marker.screenshot { out += ["![Moment \(marker.number)](\(shot.path))", ""] }
        out.append("- Session: `\(manifest.id)`")
        out.append("- Folder: `\(folder.path)`")
        out.append("- Drawn \(m.startedAt.rfc3339) to \(m.endedAt.rfc3339)")
        out.append("- Ink: \(SessionMarkdown.describeInk(m.strokes))")
        if !marker.saidAround.isEmpty {
            out.append("- Said around it:")
            out += marker.saidAround.map {
                "  - [\(SessionMarkdown.clock($0.offsetMs))] \(Self.label($0.speaker)): \($0.text)"
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// The whole session as one Markdown bundle for an agent: moments with
    /// screenshot paths, the words around them, and the transcript.
    public func agentMarkdown() throws -> String {
        try AgentExport.markdown(AgentExport.bundle(AgentSession(folder: folder)))
    }
}
