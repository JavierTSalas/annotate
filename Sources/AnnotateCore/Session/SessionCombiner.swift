import Foundation

/// Combines finished sessions into one, after the fact.
///
/// The combined session plays as one: its recordings are joined into one
/// file with no gap between them. Moments, transcript lines, screens and
/// action items keep the UTC time at which they happened. Their positions in
/// the joined file move by the length of the parts before them.
///
/// Linux-safe: it reads and writes JSON and copies screenshots. The media
/// layer joins the files (`AnnotateCapture.RecordingJoiner`) and gives this
/// type the length of each part.
///
/// The combine writes a new folder. The sources are not changed, so the
/// caller can put them away (for example in the Trash) and bring them back.
public enum SessionCombiner {
    /// The reason on the `session_ended` event of a combined session.
    public static let reason = "combined"

    public enum Failure: Error, CustomStringConvertible, Equatable {
        case tooFew
        case notFinished(String)
        case demo(String)
        case recordingNotHere(session: String, file: String)
        case sameSession(String)

        public var description: String {
            switch self {
            case .tooFew: return "Choose two or more sessions to combine."
            case .notFinished(let id): return "Session \(id) has not ended. Stop it, or let Annotate recover it, first."
            case .demo(let id): return "Session \(id) is the agent demo. It cannot be combined."
            case .recordingNotHere(let session, let file):
                return "The recording \(file) of session \(session) is not on this Mac. Download it first."
            case .sameSession(let id): return "Session \(id) is in the list twice."
            }
        }
    }

    /// One session to combine.
    public struct Source: Sendable {
        public var folder: URL
        public var manifest: SessionManifest
        public var transcript: [TranscriptSegment]
    }

    /// One recording that goes into the joined file, in play order.
    public struct MediaInput: Sendable, Equatable {
        public var session: String
        public var recording: Recording
        public var url: URL
    }

    /// What to combine, checked and in time order.
    public struct Plan: Sendable {
        /// Oldest first.
        public var sources: [Source]
        /// Every recording of every source, in play order.
        public var media: [MediaInput]
        /// The folder name of the combined session.
        public var folderName: String
        /// The name of the joined recording. Nil when no source has a recording.
        public var recordingFile: String?
    }

    /// Facts of the joined file that the media layer measured.
    public struct Joined: Sendable, Equatable {
        /// The length of each `Plan.media` entry in the joined file, in the same order.
        public var partDurationsMs: [Int64]
        public var widthPx: Int?
        public var heightPx: Int?
        public var codec: String?
        public var audioTracks: [AudioTrack]

        public init(partDurationsMs: [Int64], widthPx: Int? = nil, heightPx: Int? = nil, codec: String? = nil,
                    audioTracks: [AudioTrack] = []) {
            self.partDurationsMs = partDurationsMs
            self.widthPx = widthPx
            self.heightPx = heightPx
            self.codec = codec
            self.audioTracks = audioTracks
        }
    }

    public struct Result: Sendable {
        public var folder: URL
        public var manifest: SessionManifest
        /// True when some source had a recording and no transcript. The
        /// combined session then has no transcript, and the joined file needs one.
        public var needsTranscript: Bool
    }

    // MARK: After a crash

    /// How soon after a crash a new recording must start to be its sequel:
    /// the person opened Annotate again to go on with the same meeting.
    public static let reopenWindowMs: Int64 = 15 * 60_000

    /// The session just before `folder`, when a crash ended it a short time
    /// before `folder` started: the one to offer to combine with.
    ///
    /// Only a sure crash counts: a session with no end event (recovery has
    /// not run yet), or one that recovery closed. A session that the person
    /// stopped or quit has an end event with another reason, so it never
    /// counts. Nil too when the session before is the demo, or when its last
    /// event is more than `withinMs` before `folder` started.
    public static func crashedBefore(_ folder: URL, withinMs: Int64 = reopenWindowMs) -> URL? {
        let fm = FileManager.default
        let root = folder.deletingLastPathComponent()
        let name = folder.lastPathComponent
        guard let here = try? SessionStore.load(folder: folder),
              let names = try? fm.contentsOfDirectory(atPath: root.path) else { return nil }
        // Folder names begin with the UTC start, so the name order is the time order.
        let earlier = names.filter { !$0.hasPrefix(".") && $0 < name }.sorted()
        for candidate in earlier.reversed().prefix(3) {
            let url = root.appendingPathComponent(candidate, isDirectory: true)
            guard let events = try? SessionStore.readEvents(folder: url), let first = events.first,
                  first.type == .sessionStarted, let header = first.session else { continue }
            if header.demo == true { continue }
            guard header.startedAt < here.startedAt else { continue }
            let ended = events.last { $0.type == .sessionEnded }
            let crashed = ended == nil || ended?.reason == CrashRecovery.reason
            let lastAt = events.last?.at ?? first.at
            guard crashed, here.startedAt.milliseconds(since: lastAt) <= withinMs else { return nil }
            return url
        }
        return nil
    }

    /// The two sessions around a crash, oldest first, when `folder` is one
    /// of them: the session that crashed and the one recorded just after it.
    public static func crashPair(_ folder: URL) -> (crashed: URL, after: URL)? {
        if let before = crashedBefore(folder) { return (before, folder) }
        let root = folder.deletingLastPathComponent()
        let name = folder.lastPathComponent
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
        for next in names.filter({ !$0.hasPrefix(".") && $0 > name }).sorted().prefix(3) {
            let url = root.appendingPathComponent(next, isDirectory: true)
            guard (try? SessionStore.load(folder: url))?.demo != true else { continue }
            if crashedBefore(url)?.lastPathComponent == name { return (folder, url) }
            return nil
        }
        return nil
    }

    // MARK: Plan

    /// Loads and checks the sessions. Every one must have ended, and every
    /// recording must be on this Mac.
    public static func plan(_ folders: [URL]) throws -> Plan {
        let fm = FileManager.default
        var seen = Set<String>()
        var sources: [Source] = []
        for folder in folders {
            let id = folder.standardizedFileURL.lastPathComponent
            guard seen.insert(folder.standardizedFileURL.path).inserted else { throw Failure.sameSession(id) }
            let manifest = try SessionStore.load(folder: folder)
            if manifest.demo == true { throw Failure.demo(id) }
            if manifest.endedAt == nil || CrashRecovery.openSession(folder: folder) != nil { throw Failure.notFinished(id) }
            for r in manifest.recordings where !fm.fileExists(atPath: folder.appendingPathComponent(r.file).path) {
                throw Failure.recordingNotHere(session: id, file: r.file)
            }
            let transcript = (try? SessionStore.loadTranscript(folder: folder)) ?? []
            sources.append(Source(folder: folder, manifest: manifest, transcript: transcript))
        }
        guard sources.count >= 2 else { throw Failure.tooFew }
        sources.sort { ($0.manifest.startedAt, $0.folder.lastPathComponent) < ($1.manifest.startedAt, $1.folder.lastPathComponent) }

        var media: [MediaInput] = []
        for s in sources {
            for r in s.manifest.recordings.sorted(by: { $0.startedAt < $1.startedAt }) {
                // A source that was itself combined adds its parts' sessions as they are.
                media.append(MediaInput(session: s.manifest.id, recording: r, url: s.folder.appendingPathComponent(r.file)))
            }
        }
        let first = sources[0].manifest
        let title = sources.lazy.compactMap { $0.manifest.title }.first
        return Plan(sources: sources, media: media,
                    folderName: SessionManifest.folderName(startedAt: first.startedAt, title: title),
                    recordingFile: media.first.map { Recording.fileName(startedAt: $0.recording.startedAt, ext: "mp4") })
    }

    // MARK: Write

    /// Writes the combined session into `folder`, which must hold the
    /// joined file already (when the plan has media) and nothing else.
    ///
    /// The events carry it all, so `SessionStore.rebuild` gives the same
    /// session later.
    @discardableResult
    public static func write(_ plan: Plan, joined: Joined?, to folder: URL) throws -> Result {
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent(SessionStore.momentsDir, isDirectory: true),
                               withIntermediateDirectories: true)
        let id = folder.lastPathComponent

        // The joined recording and its parts.
        var combined: Recording?
        var partOf: [String: RecordingPart] = [:]
        func key(_ session: String, _ file: String) -> String { session + "/" + file }
        if let file = plan.recordingFile, let joined, joined.partDurationsMs.count == plan.media.count {
            var parts: [RecordingPart] = []
            var cursor: Int64 = 0
            for (input, length) in zip(plan.media, joined.partDurationsMs) {
                // A source that was combined before keeps the times of its own parts.
                if let inner = input.recording.parts, !inner.isEmpty {
                    for p in inner {
                        let part = RecordingPart(session: p.session, file: p.file, startedAt: p.startedAt,
                                                 offsetMs: cursor + p.offsetMs, durationMs: p.durationMs)
                        parts.append(part)
                    }
                } else {
                    parts.append(RecordingPart(session: input.session, file: input.recording.file,
                                               startedAt: input.recording.startedAt, offsetMs: cursor, durationMs: length))
                }
                partOf[key(input.session, input.recording.file)] =
                    RecordingPart(session: input.session, file: input.recording.file,
                                  startedAt: input.recording.startedAt, offsetMs: cursor, durationMs: length)
                cursor += length
            }
            combined = Recording(file: file, startedAt: parts[0].startedAt, endedAt: parts[parts.count - 1].endedAt,
                                 widthPx: joined.widthPx, heightPx: joined.heightPx, codec: joined.codec,
                                 audioTracks: joined.audioTracks, parts: parts)
        }

        // The header: the first source gives the settings, the first name and meeting win.
        let first = plan.sources[0].manifest
        var header = SessionManifest(id: id, title: plan.sources.lazy.compactMap { $0.manifest.title }.first,
                                     startedAt: first.startedAt, app: first.app,
                                     expiryMs: first.expiryMs, momentGapMs: first.momentGapMs,
                                     meeting: plan.sources.lazy.compactMap { $0.manifest.meeting }.first)
        header.combinedFrom = plan.sources.flatMap { s -> [CombinedSession] in
            s.manifest.combinedFrom ?? [CombinedSession(id: s.manifest.id, title: s.manifest.title,
                                                        startedAt: s.manifest.startedAt, endedAt: s.manifest.endedAt)]
        }

        // Moments: new positions, unique ids, screenshots copied.
        var events: [SessionEvent] = []
        var usedIds = Set<String>()
        var momentIds: [String: [String: String]] = [:]
        for s in plan.sources {
            for var m in s.manifest.moments {
                let oldId = m.id
                var stamp = m.endedAt
                while usedIds.contains(stamp.fileName) { stamp = stamp.advanced(byMilliseconds: 1) }
                m.id = stamp.fileName
                usedIds.insert(m.id)
                momentIds[s.manifest.id, default: [:]][oldId] = m.id
                if let file = m.recording, let part = partOf[key(s.manifest.id, file)], let combined {
                    m.recording = combined.file
                    m.videoOffsetMs = part.offsetMs + (m.videoOffsetMs ?? m.endedAt.milliseconds(since: part.startedAt))
                } else {
                    m.recording = nil
                    m.videoOffsetMs = nil
                }
                if let shot = m.screenshot {
                    let from = s.folder.appendingPathComponent(shot)
                    let name = "\(SessionStore.momentsDir)/\(m.id).png"
                    if fm.fileExists(atPath: from.path) {
                        try fm.copyItem(at: from, to: folder.appendingPathComponent(name))
                        m.screenshot = name
                    } else {
                        m.screenshot = nil
                    }
                }
                m.saidAround = nil
                events.append(SessionEvent(type: .moment, at: m.endedAt, moment: m))
            }
            for change in s.manifest.screens ?? [] {
                events.append(SessionEvent(type: .screenChanged, at: change.at, screen: change.screen))
            }
        }
        events.sort { $0.at < $1.at }

        let lastEnd = plan.sources.compactMap { $0.manifest.endedAt }.max() ?? first.startedAt
        let sessionEnd = max(lastEnd, combined?.endedAt ?? lastEnd)
        var log: [SessionEvent] = [SessionEvent(type: .sessionStarted, at: first.startedAt, session: header)]
        if let combined {
            log.append(SessionEvent(type: .recordingStarted, at: combined.startedAt, recording: combined))
        }
        log += events
        if let combined {
            log.append(SessionEvent(type: .recordingStopped, at: combined.endedAt ?? sessionEnd, recording: combined,
                                    reason: reason))
        }
        log.append(SessionEvent(type: .sessionEnded, at: sessionEnd, reason: reason))
        let encoder = AnnotateJSON.encoder(pretty: false)
        var data = Data()
        for event in log {
            data.append(try encoder.encode(event))
            data.append(0x0A)
        }
        try data.write(to: folder.appendingPathComponent(SessionStore.eventsName), options: .atomic)
        var manifest = try SessionStore.rebuild(folder: folder)

        // The transcript: lines move with their recording.
        let needsTranscript = plan.sources.contains { !$0.manifest.recordings.isEmpty && $0.transcript.isEmpty }
        if !needsTranscript {
            var lines: [TranscriptSegment] = []
            for s in plan.sources {
                let recordings = s.manifest.recordings.sorted { $0.startedAt < $1.startedAt }
                for var line in s.transcript {
                    let own = recordings.last { $0.startedAt <= line.startedAt } ?? recordings.first
                    if let own, let part = partOf[key(s.manifest.id, own.file)] {
                        line.offsetMs = part.offsetMs + line.offsetMs
                    } else {
                        line.offsetMs = manifest.timelineMs(at: line.startedAt)
                    }
                    lines.append(line)
                }
            }
            if !lines.isEmpty { manifest = try SessionStore.attachTranscript(lines, folder: folder) }
        }

        try writeWork(plan, momentIds: momentIds, to: folder)
        if plan.sources.contains(where: { SessionPrivacy.isMarked(folder: $0.folder) }) {
            try SessionPrivacy.set(true, folder: folder)
        }
        return Result(folder: folder, manifest: manifest, needsTranscript: needsTranscript)
    }

    /// Call after the combined folder moves to its final name: the session
    /// id is the folder name, so `session.json`, `SESSION.md`, the review
    /// page and `work.json` are written again with it.
    @discardableResult
    public static func settle(folder: URL) throws -> SessionManifest {
        let manifest = try SessionStore.rebuild(folder: folder)
        let url = WorkStore.url(folder)
        if let data = try? Data(contentsOf: url), var work = try? AnnotateJSON.decoder().decode(SessionWork.self, from: data) {
            work.session = manifest.id
            try AnnotateJSON.encoder().encode(work).write(to: url, options: .atomic)
            try Data(WorkMarkdown.render(work, session: try AgentSession(folder: folder)).utf8)
                .write(to: folder.appendingPathComponent(SessionWork.markdownName), options: .atomic)
        }
        return manifest
    }

    /// Joins the action items, the log and the summary of the agents.
    /// Items get new numbers in time order of their sessions.
    static func writeWork(_ plan: Plan, momentIds: [String: [String: String]], to folder: URL) throws {
        let decoder = AnnotateJSON.decoder()
        let works = plan.sources.compactMap { s -> (Source, SessionWork)? in
            guard let data = try? Data(contentsOf: WorkStore.url(s.folder)),
                  let w = try? decoder.decode(SessionWork.self, from: data) else { return nil }
            return (s, w)
        }
        guard !works.isEmpty else { return }
        let session = try AgentSession(folder: folder)
        var out = SessionWork(session: folder.lastPathComponent)
        var summaries: [SessionWork.Summary] = []
        for (source, work) in works {
            let moments = momentIds[source.manifest.id] ?? [:]
            var ids: [String: String] = [:]
            for var item in work.items {
                let newId = "A\(out.items.count + 1)"
                ids[item.id] = newId
                item.id = newId
                if let m = item.moment { item.moment = moments[m] ?? m }
                if let shot = item.screenshot, let m = item.moment {
                    item.screenshot = shot.hasPrefix(SessionStore.momentsDir + "/") ? "\(SessionStore.momentsDir)/\(m).png" : shot
                }
                let video = session.videoPosition(of: item.at)
                item.recording = video?.file
                item.videoOffsetMs = video?.offsetMs
                out.items.append(item)
            }
            for var entry in work.log {
                entry.items = entry.items.map { ids[$0] ?? $0 }
                out.log.append(entry)
            }
            if let s = work.summary { summaries.append(s) }
        }
        out.log.sort { $0.at < $1.at }
        if let last = summaries.max(by: { $0.updatedAt < $1.updatedAt }) {
            out.summary = SessionWork.Summary(text: summaries.map(\.text).joined(separator: "\n\n"),
                                              updatedAt: last.updatedAt, by: summaries[0].by)
        }
        try AnnotateJSON.encoder().encode(out).write(to: WorkStore.url(folder), options: .atomic)
        try Data(WorkMarkdown.render(out, session: session).utf8)
            .write(to: folder.appendingPathComponent(SessionWork.markdownName), options: .atomic)
    }
}
