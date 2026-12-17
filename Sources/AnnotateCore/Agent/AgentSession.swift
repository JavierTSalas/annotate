import Foundation

/// Read-only access to session folders for agents: the CLI agent commands and
/// the MCP server use it. It never writes.
public struct AgentSession: Sendable {
    public let folder: URL
    public let manifest: SessionManifest
    public let transcript: [TranscriptSegment]

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notFound(String)
        case ambiguous(String, [String])
        case noMoment(String, hint: String)

        public var description: String {
            switch self {
            case .notFound(let s): return "No session \"\(s)\". Use list_sessions or `annotate sessions list`."
            case .ambiguous(let s, let ids): return "\"\(s)\" matches \(ids.count) sessions: \(ids.joined(separator: ", "))"
            case .noMoment(let s, let hint): return "No moment \"\(s)\" in this session. \(hint)"
            }
        }
    }

    public init(folder: URL) throws {
        self.folder = folder
        manifest = try SessionStore.load(folder: folder)
        transcript = (try? SessionStore.loadTranscript(folder: folder)) ?? []
    }

    // MARK: Finding sessions

    public struct Summary: Codable, Sendable, Equatable {
        public var id: String
        public var title: String?
        public var path: String
        public var startedAt: UTCStamp
        public var endedAt: UTCStamp?
        public var moments: Int
        public var recordings: Int
        public var transcript: Bool
    }

    /// Every session in `root`, newest first. Folders that are not sessions are skipped.
    public static func list(root: URL) -> [Summary] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> Summary? in
            guard let m = try? SessionStore.load(folder: folder) else { return nil }
            return Summary(id: m.id, title: m.title, path: folder.path, startedAt: m.startedAt, endedAt: m.endedAt,
                           moments: m.moments.count, recordings: m.recordings.count, transcript: m.transcript != nil)
        }.sorted { $0.startedAt > $1.startedAt }
    }

    /// Opens a session by path, by folder name, by a unique prefix of the
    /// folder name, by a word of the title, or by `latest`.
    public static func open(_ reference: String, root: URL) throws -> AgentSession {
        let ref = reference.trimmingCharacters(in: .whitespaces)
        let path = URL(fileURLWithPath: (ref as NSString).expandingTildeInPath, isDirectory: true)
        if ref.contains("/"), FileManager.default.fileExists(atPath: path.appendingPathComponent(SessionStore.manifestName).path) {
            return try AgentSession(folder: path)
        }
        let all = list(root: root)
        if ref.lowercased() == "latest", let first = all.first { return try AgentSession(folder: URL(fileURLWithPath: first.path)) }
        if let exact = all.first(where: { $0.id == ref }) { return try AgentSession(folder: URL(fileURLWithPath: exact.path)) }
        let needle = ref.lowercased()
        var hits = all.filter { $0.id.lowercased().hasPrefix(needle) }
        if hits.isEmpty { hits = all.filter { $0.id.lowercased().contains(needle) || ($0.title?.lowercased().contains(needle) ?? false) } }
        if hits.count == 1 { return try AgentSession(folder: URL(fileURLWithPath: hits[0].path)) }
        if hits.count > 1 { throw Failure.ambiguous(ref, hits.map(\.id)) }
        throw Failure.notFound(ref)
    }

    // MARK: Time

    public func resolve(_ time: String) throws -> UTCStamp {
        try AgentTime.resolve(time, in: manifest)
    }

    /// Offset into the recording that covers `stamp`, if any.
    public func videoPosition(of stamp: UTCStamp) -> (file: String, offsetMs: Int64)? {
        let covering = manifest.recordings.last { r in
            r.startedAt <= stamp && (r.endedAt.map { stamp <= $0 } ?? true)
        }
        return covering.map { ($0.file, stamp.milliseconds(since: $0.startedAt)) }
    }

    // MARK: Screen

    /// What was on screen at `t`: the screen of a moment that covers `t`,
    /// else the last `screen_changed` entry at or before `t`.
    public func screen(at t: UTCStamp) -> ScreenContext? {
        if let m = manifest.moments.first(where: { $0.startedAt <= t && t <= $0.endedAt }), let sc = m.screen, !sc.isEmpty {
            return sc
        }
        return (manifest.screens ?? []).last { $0.at <= t }.map(\.screen).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Screen changes in `[from, to)`, with the screen active at `from` first.
    public func screenChanges(from: UTCStamp, to: UTCStamp) -> [ScreenChange] {
        let all = manifest.screens ?? []
        var out = all.filter { $0.at >= from && $0.at < to }
        if out.first?.at != from, let active = all.last(where: { $0.at < from }) { out.insert(active, at: 0) }
        return out
    }

    // MARK: Moments

    /// Moments that overlap `[from, to]`. Nil bounds are open.
    public func moments(from: UTCStamp? = nil, to: UTCStamp? = nil) -> [Moment] {
        manifest.moments.filter { m in
            (from.map { m.endedAt >= $0 } ?? true) && (to.map { m.startedAt <= $0 } ?? true)
        }
    }

    /// A moment by id, by 1-based number, or by time. A time picks the moment
    /// that contains it, else the nearest one within `toleranceMs`.
    public func moment(_ reference: String, toleranceMs: Int64 = 120_000) throws -> Moment {
        let ref = reference.trimmingCharacters(in: .whitespaces)
        if let m = manifest.moments.first(where: { $0.id == ref }) { return m }
        if let n = Int(ref), n >= 1, n <= manifest.moments.count, !ref.contains(":") { return manifest.moments[n - 1] }
        let t: UTCStamp
        do { t = try resolve(ref) } catch {
            throw Failure.noMoment(ref, hint: "Use a moment id, a number from 1 to \(manifest.moments.count), or a time. \(error)")
        }
        if let m = nearestMoment(to: t, toleranceMs: toleranceMs) { return m }
        throw Failure.noMoment(ref, hint: missHint(t))
    }

    /// Names the nearest moment, so that an agent can recover from a near miss.
    func missHint(_ t: UTCStamp) -> String {
        guard let near = nearestMoment(to: t, toleranceMs: .max) else { return "The session has no moments." }
        let gap = abs(t.milliseconds(since: near.endedAt)) / 1000
        let side = t < near.startedAt ? "after" : "before"
        return "Nearest: moment \(number(of: near)) at \(AgentTime.clock(near.endedAt)), \(gap / 60)m \(gap % 60)s \(side) \(AgentTime.clock(t)). It has id \(near.id)."
    }

    public func nearestMoment(to t: UTCStamp, toleranceMs: Int64) -> Moment? {
        func distance(_ m: Moment) -> Int64 {
            if t < m.startedAt { return m.startedAt.milliseconds(since: t) }
            if t > m.endedAt { return t.milliseconds(since: m.endedAt) }
            return 0
        }
        return manifest.moments
            .map { ($0, distance($0)) }
            .filter { $0.1 <= toleranceMs }
            .min { $0.1 < $1.1 }?.0
    }

    /// The moment number, 1-based.
    public func number(of moment: Moment) -> Int {
        (manifest.moments.firstIndex { $0.id == moment.id } ?? 0) + 1
    }

    /// The words around a moment: stored `said_around`, or computed from the transcript.
    public func saidAround(_ moment: Moment) -> [TranscriptSegment] {
        moment.saidAround ?? TranscriptMerger.saidAround(transcript, moment: moment)
    }

    public func screenshotURL(_ moment: Moment) -> URL? {
        guard let s = moment.screenshot else { return nil }
        let url = folder.appendingPathComponent(s)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Transcript

    /// Segments that overlap `[from, to]`. Nil bounds are open.
    public func transcript(from: UTCStamp? = nil, to: UTCStamp? = nil) -> [TranscriptSegment] {
        transcript.filter { s in
            (from.map { s.endedAt >= $0 } ?? true) && (to.map { s.startedAt <= $0 } ?? true)
        }
    }
}
