import Foundation

/// One invitee or participant of the meeting that a session recorded.
public struct LibraryPerson: Codable, Sendable, Equatable, Hashable {
    public var name: String?
    public var email: String?
    public var isSelf: Bool
    public var organizer: Bool

    public init(name: String? = nil, email: String? = nil, isSelf: Bool = false, organizer: Bool = false) {
        self.name = name
        self.email = email
        self.isSelf = isSelf
        self.organizer = organizer
    }

    /// The name to show: the display name, else the email, else "Unknown".
    public var label: String { name ?? email ?? "Unknown" }

    /// One or two capital letters for an avatar.
    public var initials: String {
        let source = name ?? email.map { String($0.prefix { $0 != "@" }) } ?? "?"
        let words = source.split { !$0.isLetter && !$0.isNumber }
        let letters = words.prefix(2).compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }
}

/// The sync state of a session, as the library shows it.
public struct LibrarySync: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// No sync job exists for the session.
        case local
        case queued
        case syncing
        /// Waits for the network, a sign-in or a retry.
        case waiting
        case synced
        case failed
    }

    public var state: State
    public var destination: SyncDestination?
    /// A link to the folder at the destination: a Drive web link, or a
    /// `file://` link into the local Drive folder.
    public var link: String?
    public var message: String?

    public init(state: State, destination: SyncDestination? = nil, link: String? = nil, message: String? = nil) {
        self.state = state
        self.destination = destination
        self.link = link
        self.message = message
    }

    public static let local = LibrarySync(state: .local)

    /// The library state of one sync job.
    public init(job: SyncJob) {
        switch job.state {
        case .queued: state = .queued
        case .running: state = .syncing
        case .retrying, .waitingForNetwork, .waitingForSignIn: state = .waiting
        case .done: state = .synced
        case .failed: state = .failed
        }
        destination = job.destination
        link = LibrarySync.folderLink(of: job)
        message = job.lastError?.message
    }

    /// The link of the job. In Google mode the Drive folder exists before the
    /// upload ends, so its link is known from the folder id.
    public static func folderLink(of job: SyncJob) -> String? {
        if let link = job.link { return link }
        if job.destination == .google, let id = job.remoteFolders[""], !id.isEmpty {
            return "https://drive.google.com/drive/folders/\(id)"
        }
        return nil
    }
}

/// One row of the sessions library.
public struct LibraryEntry: Codable, Sendable, Equatable, Identifiable {
    /// The folder name.
    public var id: String
    public var folderPath: String
    /// The meeting title, else the session title. Nil when neither exists.
    public var title: String?
    /// For example "Google Meet".
    public var meetingProvider: String?
    /// The meeting code, for example `abc-defg-hij`, and the calendar event, when known.
    public var meetingCode: String?
    public var calendarEventId: String?
    public var startedAt: UTCStamp
    public var endedAt: UTCStamp?
    /// The length of the recordings, else of the session.
    public var durationMs: Int64?
    public var moments: Int
    public var hasRecording: Bool
    public var hasTranscript: Bool
    public var hasReviewPage: Bool
    /// The people of the meeting, without the person who recorded it.
    public var people: [LibraryPerson]
    public var sync: LibrarySync
    /// Title, summary, topics and tags that Claude Code made. Nil until then.
    public var insights: SessionInsights?
    /// True when the session has words or ink, and its insights are missing or stale.
    public var needsInsights: Bool = false

    public var folder: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }

    /// The title to show: the meeting or session title, else the title that
    /// Claude Code suggested.
    public var displayTitle: String { title ?? insights?.title ?? "Untitled session" }
}

/// A search hit in the library: the entry and where the words matched.
public struct LibraryHit: Sendable, Equatable {
    public enum Place: String, Sendable {
        case title, people, insights, transcript, moment
    }

    public var entry: LibraryEntry
    public var place: Place
    /// A short excerpt around the match. Nil for a title match.
    public var snippet: String?
    /// The position in the recording of a transcript match.
    public var offsetMs: Int64?
}

/// Every session under a root folder, newest first, with search.
///
/// The library reads each `session.json` and `transcript.json` once, and
/// again only when the file changes, so a refresh of a large folder costs
/// one directory listing and one `stat` for each session.
public final class SessionLibrary: @unchecked Sendable {
    public let root: URL
    /// The sync queue file. Nil: no sync state.
    public let syncQueueURL: URL?

    private struct Cached {
        var manifestStamp: Date
        var transcriptStamp: Date?
        var insightsStamp: Date?
        var entry: LibraryEntry
        var searchTitle: String
        var searchPeople: String
        /// Lowercased transcript lines with their offsets.
        var lines: [(offsetMs: Int64, text: String, lower: String)]
        var momentText: [(offsetMs: Int64?, lower: String)]
        var searchInsights: String
        /// Everything above in one lowercased string, built once per read, so a
        /// search does not join the transcript again for each session and each key.
        var searchAll: String = ""
    }

    private let lock = NSLock()
    private var cache: [String: Cached] = [:]
    private var ordered: [String] = []

    public init(root: URL, syncQueueURL: URL? = SessionLibrary.defaultSyncQueueURL) {
        self.root = root
        self.syncQueueURL = syncQueueURL
    }

    /// `<support>/sync-queue.json`. `ANNOTATE_SUPPORT_DIR` overrides the support folder.
    public static var defaultSyncQueueURL: URL {
        let env = ProcessInfo.processInfo.environment["ANNOTATE_SUPPORT_DIR"]
        let dir = env.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? AnnotateSettings.supportDirectory
        return dir.appendingPathComponent("sync-queue.json")
    }

    /// The entries of the last refresh, newest first.
    public var entries: [LibraryEntry] {
        lock.lock(); defer { lock.unlock() }
        return ordered.compactMap { cache[$0]?.entry }
    }

    /// Reads the folder again. Unchanged sessions come from the cache.
    @discardableResult
    public func refresh() -> [LibraryEntry] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles])) ?? []
        let jobs = loadJobs()
        lock.lock()
        let old = cache
        lock.unlock()

        var next: [String: Cached] = [:]
        for folder in folders {
            let manifestURL = folder.appendingPathComponent(SessionStore.manifestName)
            guard let manifestStamp = Self.modified(manifestURL) else { continue }
            let transcriptStamp = Self.modified(folder.appendingPathComponent(SessionStore.transcriptName))
            let insightsStamp = Self.modified(folder.appendingPathComponent(SessionInsights.fileName))
            let key = folder.lastPathComponent
            var item: Cached
            if let hit = old[key], hit.manifestStamp == manifestStamp, hit.transcriptStamp == transcriptStamp,
               hit.insightsStamp == insightsStamp {
                item = hit
                item.entry.hasReviewPage = fm.fileExists(atPath: folder.appendingPathComponent("review.html").path)
            } else if let fresh = Self.read(folder: folder, manifestStamp: manifestStamp, transcriptStamp: transcriptStamp,
                                            insightsStamp: insightsStamp) {
                item = fresh
            } else {
                continue
            }
            item.entry.sync = Self.sync(for: item.entry.id, jobs: jobs)
            next[key] = item
        }
        let order = next.keys.sorted {
            let a = next[$0]!.entry, b = next[$1]!.entry
            return a.startedAt != b.startedAt ? a.startedAt > b.startedAt : a.id > b.id
        }
        lock.lock()
        cache = next
        ordered = order
        lock.unlock()
        return order.compactMap { next[$0]?.entry }
    }

    /// Entries whose title, people, transcript or moment words contain every
    /// word of the query. An empty query returns every entry.
    public func search(_ query: String) -> [LibraryHit] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        lock.lock()
        let items = ordered.compactMap { cache[$0] }
        lock.unlock()
        guard !words.isEmpty else { return items.map { LibraryHit(entry: $0.entry, place: .title) } }
        var hits: [LibraryHit] = []
        for item in items {
            if let hit = Self.match(item, words: words) { hits.append(hit) }
        }
        return hits
    }

    // MARK: Reading

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private func loadJobs() -> [SyncJob] {
        guard let syncQueueURL else { return [] }
        return (try? SyncQueueStore(url: syncQueueURL).load().jobs) ?? []
    }

    static func sync(for sessionId: String, jobs: [SyncJob]) -> LibrarySync {
        let mine = jobs.filter { $0.sessionId == sessionId }
        guard let job = mine.max(by: { $0.updatedAt < $1.updatedAt }) else { return .local }
        return LibrarySync(job: job)
    }

    private static func read(folder: URL, manifestStamp: Date, transcriptStamp: Date?, insightsStamp: Date?) -> Cached? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(SessionStore.manifestName)),
              let manifest = try? AnnotateJSON.decoder().decode(SessionManifest.self, from: data) else { return nil }
        let meeting = try? AnnotateJSON.decoder().decode(MeetingFields.self, from: data).meeting
        let transcript = (try? SessionStore.loadTranscript(folder: folder)) ?? []
        let fm = FileManager.default

        let people = (meeting?.participants ?? [])
            .filter { $0.isSelf != true }
            .map { LibraryPerson(name: $0.name, email: $0.email, isSelf: false, organizer: $0.organizer ?? false) }
            .reduce(into: [LibraryPerson]()) { out, p in
                if !out.contains(where: { ($0.email != nil && $0.email == p.email) || ($0.email == nil && $0.name == p.name) }) {
                    out.append(p)
                }
            }
        let recordingMs = manifest.recordings.compactMap(\.durationMs).reduce(Int64(0), +)
        let duration = recordingMs > 0 ? recordingMs : manifest.endedAt.map { $0.milliseconds(since: manifest.startedAt) }
        let hasRecording = manifest.recordings.contains {
            let path = folder.appendingPathComponent($0.file).path
            return fm.fileExists(atPath: path)
        }
        let title = meeting?.title.flatMap { $0.isEmpty ? nil : $0 } ?? manifest.title
        let insights = SessionInsights.load(folder: folder)
        let source = SessionInsights.fingerprint(manifest: manifest, transcript: transcript)
        let entry = LibraryEntry(
            id: manifest.id, folderPath: folder.path, title: title, meetingProvider: meeting?.providerName,
            meetingCode: meeting?.code, calendarEventId: meeting?.calendarEventId,
            startedAt: manifest.startedAt, endedAt: manifest.endedAt, durationMs: duration,
            moments: manifest.moments.count, hasRecording: hasRecording, hasTranscript: !transcript.isEmpty,
            hasReviewPage: fm.fileExists(atPath: folder.appendingPathComponent("review.html").path),
            people: people, sync: .local, insights: insights,
            needsInsights: (!transcript.isEmpty || !manifest.moments.isEmpty) && insights?.source != source)
        let base = manifest.recordings.first?.startedAt ?? manifest.startedAt
        var cached = Cached(
            manifestStamp: manifestStamp, transcriptStamp: transcriptStamp, insightsStamp: insightsStamp, entry: entry,
            searchTitle: [title, manifest.title, manifest.id].compactMap { $0 }.joined(separator: " ").lowercased(),
            searchPeople: people.map { [$0.name, $0.email].compactMap { $0 }.joined(separator: " ") }
                .joined(separator: " ").lowercased(),
            lines: transcript.map { ($0.offsetMs, $0.text, $0.text.lowercased()) },
            momentText: manifest.moments.map {
                ($0.videoOffsetMs ?? $0.endedAt.milliseconds(since: base),
                 SessionMarkdown.describeInk($0.strokes).lowercased())
            },
            searchInsights: insights?.searchText ?? "")
        cached.searchAll = [cached.searchTitle, cached.searchPeople, cached.searchInsights,
                            cached.lines.map(\.lower).joined(separator: " "),
                            cached.momentText.map(\.lower).joined(separator: " ")].joined(separator: " ")
        return cached
    }

    private static func match(_ item: Cached, words: [String]) -> LibraryHit? {
        guard words.allSatisfy({ item.searchAll.contains($0) }) else { return nil }
        let meta = item.searchTitle + " " + item.searchPeople
        if words.allSatisfy({ item.searchTitle.contains($0) }) {
            return LibraryHit(entry: item.entry, place: .title)
        }
        if words.allSatisfy({ meta.contains($0) }) {
            return LibraryHit(entry: item.entry, place: .people, snippet: item.entry.people.map(\.label).joined(separator: ", "))
        }
        if words.allSatisfy({ (meta + " " + item.searchInsights).contains($0) }), let ins = item.entry.insights {
            let hit = ([ins.summary].compactMap { $0 } + ins.topics + ins.tags + ins.keywords + ins.actionItems)
                .first { t in words.contains { t.lowercased().contains($0) } }
            return LibraryHit(entry: item.entry, place: .insights, snippet: hit ?? ins.summary)
        }
        // The first transcript line with the most query words.
        var best: (index: Int, score: Int)?
        for (i, line) in item.lines.enumerated() {
            let score = words.filter { line.lower.contains($0) }.count
            if score > 0, score > (best?.score ?? 0) { best = (i, score) }
            if score == words.count { break }
        }
        if let best {
            let line = item.lines[best.index]
            return LibraryHit(entry: item.entry, place: .transcript,
                              snippet: snippet(line.text, around: words.first { line.lower.contains($0) } ?? ""),
                              offsetMs: line.offsetMs)
        }
        let moment = item.momentText.first { m in words.contains { m.lower.contains($0) } }
        return LibraryHit(entry: item.entry, place: .moment, snippet: moment?.lower, offsetMs: moment?.offsetMs ?? nil)
    }

    /// At most `radius` characters on each side of the first match.
    static func snippet(_ text: String, around word: String, radius: Int = 60) -> String {
        guard !word.isEmpty, let range = text.range(of: word, options: .caseInsensitive) else {
            return String(text.prefix(radius * 2))
        }
        let start = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        var out = String(text[start..<end]).trimmingCharacters(in: .whitespaces)
        if start > text.startIndex { out = "…" + out }
        if end < text.endIndex { out += "…" }
        return out
    }
}

/// The `meeting` key of `session.json`, read loosely: only the fields the
/// library shows. A newer or older writer never makes the read fail.
struct MeetingFields: Decodable {
    struct Meeting: Decodable {
        struct Participant: Decodable {
            var name: String?
            var email: String?
            var isSelf: Bool?
            var organizer: Bool?
        }

        var title: String?
        var providerName: String?
        var code: String?
        var calendarEventId: String?
        var participants: [Participant]?
    }

    var meeting: Meeting?

    enum CodingKeys: String, CodingKey { case meeting }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        meeting = try? c.decodeIfPresent(Meeting.self, forKey: .meeting)
    }
}
