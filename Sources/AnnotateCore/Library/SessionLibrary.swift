import Foundation

/// One invitee or participant of the meeting that a session recorded.
public struct LibraryPerson: Codable, Sendable, Equatable, Hashable {
    public var name: String?
    public var email: String?
    public var isSelf: Bool
    public var organizer: Bool
    /// The calendar answer: `accepted`, `declined`, `tentative` or `needsAction`.
    public var response: String?

    public init(name: String? = nil, email: String? = nil, isSelf: Bool = false, organizer: Bool = false,
                response: String? = nil) {
        self.name = name
        self.email = email
        self.isSelf = isSelf
        self.organizer = organizer
        self.response = response
    }

    /// The name to show: the display name, else the email, else "Unknown".
    public var label: String { name ?? email ?? "Unknown" }

    /// Every form of the name, for the search index.
    var searchText: String { [name, email, shortLabel].compactMap { $0 }.joined(separator: " ") }

    /// A short name: the display name, else a name made from the email, so
    /// that `dana.ruiz@example.com` reads "Dana Ruiz". Google often gives the
    /// email alone.
    public var shortLabel: String {
        if let name, !name.isEmpty { return name }
        guard let local = email?.split(separator: "@").first, !local.isEmpty else { return label }
        let words = local.split { ".-_+".contains($0) }
        guard !words.isEmpty, words.allSatisfy({ $0.allSatisfy(\.isLetter) }) else { return String(local) }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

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
        case .retrying, .waitingForNetwork, .waitingForSignIn, .waitingForKeychain: state = .waiting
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
    /// The join link, and the scheduled times of the invite, when known.
    public var meetingURL: String?
    public var scheduledStart: UTCStamp?
    public var scheduledEnd: UTCStamp?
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
    /// Where it happened, from the screens it saw, for example "Rummage in Google Chrome".
    public var context: String?
    /// A name from the first thing that someone said.
    public var spoken: String?
    /// The apps, window titles and sites that were on screen, each once.
    public var screens: [String]?
    /// Action items that agents recorded: all, and those still open.
    public var actionItems: Int = 0
    public var openItems: Int = 0

    /// True for a recorded call or a session with a calendar invite.
    public var isMeeting: Bool { calendarEventId != nil || meetingProvider != nil }
    /// Nothing was captured: no recording, no words, no drawing.
    public var isEmpty: Bool { !hasRecording && !hasTranscript && moments == 0 && recordingElsewhere != true }
    /// The recording is in Drive and not on this Mac.
    public var recordingElsewhere: Bool?
    /// The person marked it: no AI service gets its text. See `SessionPrivacy`.
    public var keptFromAI: Bool?
    /// The agent demo. It never syncs, takes no name from a model, and counts in no storage.
    public var isDemo: Bool?
    /// A quick test or a mistake, not something to keep: empty, or shorter than
    /// `minMs` with no meeting, no name that a person gave, and no action item.
    public func isShort(_ minMs: Int64) -> Bool {
        guard minMs > 0 else { return false }
        if isEmpty { return true }
        if isMeeting || isDemo == true || givenTitle != nil || actionItems > 0 { return false }
        return (durationMs ?? 0) < minMs
    }
    public var speakers: SpeakerNames { SpeakerNames(people: people) }

    public var folder: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }

    /// The meeting or session title when it says something. A bare Meet code does not.
    public var givenTitle: String? { title.flatMap { SessionTitle.isGeneric($0) ? nil : SessionTitle.clean($0) } }

    /// Where the shown title comes from, so that the UI can tell a name that
    /// Annotate wrote from a name that a person gave.
    public enum TitleSource: String, Codable, Sendable {
        /// The calendar, the meeting, or the person.
        case given
        /// The name that the language model wrote from the words and the screens.
        case written
        /// The first thing that someone said.
        case spoken
        /// The window that was in front.
        case screen
        /// The day and time: nothing else is known.
        case time

        public var isAutomatic: Bool { self != .given }
        /// For a tooltip. Nil for a given title.
        public var explanation: String? {
            switch self {
            case .given: return nil
            case .written: return "Named from what was said and shown"
            case .spoken: return "Named from the transcript"
            case .screen: return "Named from the window in front"
            case .time: return "Named by its time"
            }
        }
    }

    public var titleSource: TitleSource { named.source }
    /// The title to show. It never reads "Untitled session".
    public var displayTitle: String { named.title }

    private var named: (title: String, source: TitleSource) {
        if let t = givenTitle { return (t, .given) }
        if let t = insights?.title, !SessionTitle.isGeneric(t) { return (t, .written) }
        if let t = spoken { return (t, .spoken) }
        if isMeeting { return ((meetingProvider.map { $0 + " call" }) ?? "Meeting", .time) }
        if let t = context { return (t, .screen) }
        return (SessionTitle.byTime(startedAt, recording: hasRecording || recordingElsewhere == true), .time)
    }

    /// A second line under a calendar title, so that each "Weekly sync" says what it was about.
    public var subtitle: String? {
        let shown = displayTitle
        if let t = insights?.title, t.caseInsensitiveCompare(shown) != .orderedSame { return t }
        return insights?.summary
    }
}

/// A search hit in the library: the entry and where the words matched.
public struct LibraryHit: Sendable, Equatable {
    public enum Place: String, Sendable {
        case title, people, insights, transcript, moment, screen, action
    }

    public var entry: LibraryEntry
    public var place: Place
    /// A short excerpt around the match. Nil for a title match.
    public var snippet: String?
    /// The position in the recording of a transcript match.
    public var offsetMs: Int64?
    /// How well it matches. Higher is better. 0 without a query.
    public var score: Double
    /// Lines that have every word.
    public var matches: Int

    public init(entry: LibraryEntry, place: Place, snippet: String? = nil, offsetMs: Int64? = nil,
                score: Double = 0, matches: Int = 0) {
        self.entry = entry
        self.place = place
        self.snippet = snippet
        self.offsetMs = offsetMs
        self.score = score
        self.matches = matches
    }
}

/// The result of one search.
public struct LibraryResult: Sendable, Equatable {
    /// Newest first. Sort by `score` for the best match first. With `best`, the best match is first.
    public var hits: [LibraryHit]
    /// How many sessions match, also when `hits` has the best ones only.
    public var total: Int
    /// Words that were corrected, for example "rummage" for "rumage". Nil when the query ran as typed.
    public var corrected: String?

    public init(hits: [LibraryHit], total: Int? = nil, corrected: String? = nil) {
        self.hits = hits
        self.total = total ?? hits.count
        self.corrected = corrected
    }
}

/// The sessions folder as a list: newest first, with search.
///
/// The library reads each session once, and again only when its files change.
/// The rows and the words live in a `SearchIndex` file, so a start reads one
/// file instead of every session. A refresh of a large folder costs one
/// directory listing and a few `stat` calls for each session. Everything here
/// works offline: recordings can be in Drive, the words are on this Mac.
public final class SessionLibrary: @unchecked Sendable {
    public let root: URL
    /// The sync queue file. Nil: no sync state.
    public let syncQueueURL: URL?

    private struct Cached {
        var stamp: String
        var entry: LibraryEntry
    }

    private let lock = NSLock()
    private let refreshLock = NSLock()
    private var cache: [String: Cached] = [:]
    private var ordered: [String] = []
    private var restored = false
    #if canImport(SQLite3)
    private let index: SearchIndex?
    #else
    private var documents: [String: SearchDocument] = [:]
    #endif

    /// - Parameter indexURL: the search index file. Nil keeps the index in memory.
    public init(root: URL, syncQueueURL: URL? = SessionLibrary.defaultSyncQueueURL, indexURL: URL? = nil) {
        self.root = root
        self.syncQueueURL = syncQueueURL
        #if canImport(SQLite3)
        index = (try? SearchIndex(url: indexURL)) ?? (try? SearchIndex(url: nil))
        #endif
    }

    private static var supportFolder: URL {
        let env = ProcessInfo.processInfo.environment["ANNOTATE_SUPPORT_DIR"]
        return env.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? AnnotateSettings.supportDirectory
    }

    /// `<support>/sync-queue.json`. `ANNOTATE_SUPPORT_DIR` overrides the support folder.
    public static var defaultSyncQueueURL: URL { supportFolder.appendingPathComponent("sync-queue.json") }

    /// The index file of a sessions folder: `<support>/index/<hash of the path>.sqlite`.
    public static func defaultIndexURL(root: URL) -> URL {
        var h: UInt64 = 1469598103934665603
        for b in root.standardizedFileURL.path.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return supportFolder.appendingPathComponent("index/\(String(h, radix: 16)).sqlite")
    }

    /// The entries of the last refresh, newest first.
    public var entries: [LibraryEntry] {
        lock.lock(); defer { lock.unlock() }
        return ordered.compactMap { cache[$0]?.entry }
    }

    /// Fills the library from the index file, with no read of a session
    /// folder. `refresh` then checks what changed.
    @discardableResult
    public func restore() -> [LibraryEntry] {
        refreshLock.lock(); defer { refreshLock.unlock() }
        restoreLocked()
        return entries
    }

    private func restoreLocked() {
        guard !restored else { return }
        restored = true
        #if canImport(SQLite3)
        guard let rows = try? index?.stored(), !rows.isEmpty else { return }
        let decoder = JSONDecoder()
        var next: [String: Cached] = [:]
        for row in rows {
            guard let entry = try? decoder.decode(LibraryEntry.self, from: row.entry) else { continue }
            next[row.key] = Cached(stamp: row.stamp, entry: entry)
        }
        store(next)
        #endif
    }

    private func store(_ next: [String: Cached]) {
        let order = next.keys.sorted {
            let a = next[$0]!.entry, b = next[$1]!.entry
            return a.startedAt != b.startedAt ? a.startedAt > b.startedAt : a.id > b.id
        }
        lock.lock()
        cache = next
        ordered = order
        lock.unlock()
    }

    /// Reads the folder again. Unchanged sessions come from the cache.
    @discardableResult
    public func refresh(now: UTCStamp = .now()) -> [LibraryEntry] {
        refreshLock.lock(); defer { refreshLock.unlock() }
        restoreLocked()
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles])) ?? []
        let jobs = loadJobs()
        lock.lock()
        let old = cache
        lock.unlock()

        var next: [String: Cached] = [:]
        var changed: [SearchDocument] = []
        for folder in folders {
            guard let stamp = Self.stamp(folder) else { continue }
            let key = folder.lastPathComponent
            var item: Cached
            if let hit = old[key], hit.stamp == stamp, hit.entry.folderPath == folder.path {
                item = hit
            } else if let fresh = Self.read(folder: folder, stamp: stamp) {
                item = Cached(stamp: stamp, entry: fresh.entry)
                changed.append(fresh.document)
            } else {
                continue
            }
            item.entry.sync = Self.sync(for: item.entry.id, jobs: jobs)
            next[key] = item
        }
        let gone = old.keys.filter { next[$0] == nil }
        #if canImport(SQLite3)
        // Small batches, so that a search never waits long behind a first read.
        var rest = changed[...]
        while !rest.isEmpty {
            try? index?.put(Array(rest.prefix(50)))
            rest = rest.dropFirst(50)
        }
        try? index?.remove(Array(gone))
        #else
        lock.lock()
        for d in changed { documents[d.key] = d }
        for k in gone { documents[k] = nil }
        lock.unlock()
        #endif
        store(next)
        return entries
    }

    /// Entries that match the query, newest first. See `SearchQuery` for the
    /// words and filters. An empty query returns every entry.
    public func search(_ query: String) -> [LibraryHit] { find(query).hits }

    /// `search`, with the correction of a misspelled word when nothing matches as typed.
    ///
    /// - Parameter best: Only this many, the best first. The search panel shows five, and
    ///   the line that matched costs a query for each session. `total` still counts all.
    public func find(_ text: String, best: Int? = nil, isMeeting: (LibraryEntry) -> Bool = { $0.isMeeting }) -> LibraryResult {
        let query = SearchQuery(text)
        lock.lock()
        let items = ordered.compactMap { key in cache[key].map { (key, $0.entry) } }
        lock.unlock()
        guard !query.isEmpty else {
            return LibraryResult(hits: items.map { LibraryHit(entry: $0.1, place: .title) })
        }
        let allowed = items.filter { query.accepts($0.1, isMeeting: isMeeting($0.1)) }
        #if canImport(SQLite3)
        guard let index else { return LibraryResult(hits: []) }
        func run(_ q: SearchQuery) -> LibraryResult {
            if q.terms.isEmpty {
                let out = (try? index.containing(q.excluded)) ?? []
                let hits = allowed.filter { !out.contains($0.0) }.map { LibraryHit(entry: $0.1, place: .title) }
                return LibraryResult(hits: best.map { Array(hits.prefix($0)) } ?? hits, total: hits.count)
            }
            let scores = Dictionary(((try? index.search(q)) ?? []).map { ($0.key, $0.score) }, uniquingKeysWith: { a, _ in a })
            var found = allowed.compactMap { key, entry in scores[key].map { (key: key, entry: entry, score: $0) } }
            let total = found.count
            if let best {
                found.sort { $0.score != $1.score ? $0.score > $1.score : $0.entry.startedAt > $1.entry.startedAt }
                found = Array(found.prefix(best))
            }
            return LibraryResult(hits: found.map { f in
                Self.hit(f.entry, query: q, score: f.score) { (try? index.bestLine(q, in: f.key)) ?? nil }
            }, total: total)
        }
        let result = run(query)
        if result.hits.isEmpty, let better = (try? index.corrected(query)) ?? nil {
            var found = run(better)
            if !found.hits.isEmpty {
                found.corrected = better.terms.map { $0.words.joined(separator: " ") }.joined(separator: " ")
                return found
            }
        }
        return result
        #else
        lock.lock()
        let documents = self.documents
        lock.unlock()
        var hits: [LibraryHit] = allowed.compactMap { key, entry in
            guard let d = documents[key] else { return nil }
            let words = SearchQuery.words(([d.title, d.people, d.topics, d.summary] + d.lines.map(\.text)).joined(separator: "\n"))
            guard query.terms.allSatisfy({ SearchQuery.found($0, in: words) }),
                  !query.excluded.contains(where: { SearchQuery.found($0, in: words) }) else { return nil }
            if query.terms.isEmpty { return LibraryHit(entry: entry, place: .title) }
            return Self.hit(entry, query: query, score: Double(query.score(d.title) * 10 + query.score(d.people) * 5 + 1)) {
                let all = d.lines.filter { query.matches(allIn: $0.text) }
                if let best = all.min(by: { $0.kind.rawValue < $1.kind.rawValue }) { return (best, all.count) }
                return d.lines.map { ($0, query.score($0.text)) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }.map { ($0.0, 1) }
            }
        }
        let total = hits.count
        if let best {
            hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.entry.startedAt > $1.entry.startedAt }
            hits = Array(hits.prefix(best))
        }
        return LibraryResult(hits: hits, total: total)
        #endif
    }

    /// Single lines of every session that have all words: what was said, drawn or
    /// shown, with the place in the recording. The best first.
    public func findLines(_ text: String, kinds: [SearchDocument.Kind], limit: Int = 5)
        -> (hits: [LibraryHit], total: Int) {
        let query = SearchQuery(text)
        lock.lock()
        let entries = cache
        lock.unlock()
        #if canImport(SQLite3)
        guard let found = try? index?.lines(query, kinds: kinds, limit: limit) else { return ([], 0) }
        let hits = found.lines.compactMap { row in
            entries[row.key].map { Self.hit($0.entry, query: query, score: 0, found: (row.line, 1)) }
        }
        return (hits, found.total)
        #else
        return ([], 0)
        #endif
    }

    /// Where the words matched, and what to show for it.
    private static func hit(_ e: LibraryEntry, query: SearchQuery, score: Double,
                            line: () -> (line: SearchDocument.Line, count: Int)?) -> LibraryHit {
        let names = e.people.map(\.searchText).joined(separator: " ")
        let title = [e.displayTitle, e.title ?? ""].joined(separator: " ")
        if query.matches(allIn: title) { return LibraryHit(entry: e, place: .title, score: score) }
        if query.matches(allIn: title + " " + names) {
            return LibraryHit(entry: e, place: .people, snippet: e.people.map(\.shortLabel).joined(separator: ", "), score: score)
        }
        let found = line()
        if let found, found.line.kind == .transcript, query.matches(allIn: found.line.text) || e.insights == nil {
            return hit(e, query: query, score: score, found: found)
        }
        if let ins = e.insights {
            let parts = [ins.summary].compactMap { $0 } + ins.actionItems + ins.topics + ins.tags + ins.keywords + ins.chapters.map(\.title)
            if let part = parts.first(where: { query.matches(allIn: $0) }) {
                return LibraryHit(entry: e, place: .insights, snippet: part, score: score)
            }
        }
        if let found { return hit(e, query: query, score: score, found: found) }
        return LibraryHit(entry: e, place: .insights, snippet: e.insights?.summary, score: score)
    }

    private static func hit(_ e: LibraryEntry, query: SearchQuery, score: Double,
                            found: (line: SearchDocument.Line, count: Int)) -> LibraryHit {
        let place: LibraryHit.Place
        switch found.line.kind {
        case .transcript: place = .transcript
        case .moment: place = .moment
        case .screen, .onScreen: place = .screen
        case .action: place = .action
        }
        let word = query.highlights.first { SearchQuery.fold(found.line.text).contains($0) } ?? ""
        return LibraryHit(entry: e, place: place, snippet: snippet(found.line.text, around: word),
                          offsetMs: found.line.offsetMs, score: score, matches: found.count)
    }

    // MARK: Text on screen

    #if canImport(SQLite3)
    /// The screenshots and recordings of a session with text that nobody read yet.
    public func unreadFiles(_ entry: LibraryEntry) -> [(file: String, stamp: String)] {
        guard let index, let manifest = try? SessionStore.load(folder: entry.folder) else { return [] }
        let have = (try? index.seenFiles(entry.folder.lastPathComponent)) ?? [:]
        let files = manifest.moments.compactMap(\.screenshot) + manifest.recordings.map(\.file)
        return files.compactMap { file in
            guard let stamp = Self.fileStamp(entry.folder.appendingPathComponent(file)), have[file] != stamp else { return nil }
            return (file, stamp)
        }
    }

    /// Adds the text of a screenshot or a recording to the index of its session.
    public func addSeenText(_ entry: LibraryEntry, file: String, stamp: String, lines: [(offsetMs: Int64?, text: String)]) {
        guard let index else { return }
        try? index.setSeen(entry.folder.lastPathComponent, file: file, stamp: stamp, lines: lines)
    }

    /// The text that was visible on screen, for a name and a summary. Empty before it was read.
    public func seenText(_ entry: LibraryEntry) -> [(offsetMs: Int64?, text: String)] {
        ((try? index?.seenText(entry.folder.lastPathComponent)) ?? nil) ?? []
    }

    /// Indexes a session again, after `addSeenText`.
    public func reindex(_ entry: LibraryEntry) {
        guard let stamp = Self.stamp(entry.folder), let fresh = Self.read(folder: entry.folder, stamp: stamp) else { return }
        try? index?.put([fresh.document])
    }
    #endif

    // MARK: Reading

    /// The modification time and size of a file. Nil when it does not exist.
    static func fileStamp(_ url: URL) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let ms = Int64(((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000)
        return "\(ms)/\((a[.size] as? NSNumber)?.int64Value ?? 0)"
    }

    /// The state of every file that a library row comes from. Nil when the folder is not a session.
    private static func stamp(_ folder: URL) -> String? {
        guard let manifest = fileStamp(folder.appendingPathComponent(SessionStore.manifestName)) else { return nil }
        let rest = [SessionStore.transcriptName, SessionInsights.fileName, SessionWork.fileName, "review.html", OffloadManifest.fileName,
                    SessionPrivacy.fileName]
            .map { fileStamp(folder.appendingPathComponent($0)) ?? "-" }
        return ([manifest] + rest).joined(separator: " ")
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

    private static func read(folder: URL, stamp: String) -> (entry: LibraryEntry, document: SearchDocument)? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(SessionStore.manifestName)),
              let manifest = try? AnnotateJSON.decoder().decode(SessionManifest.self, from: data) else { return nil }
        let meeting = try? AnnotateJSON.decoder().decode(MeetingFields.self, from: data).meeting
        let transcript = (try? SessionStore.loadTranscript(folder: folder)) ?? []
        let work = (try? Data(contentsOf: folder.appendingPathComponent(SessionWork.fileName)))
            .flatMap { try? AnnotateJSON.decoder().decode(SessionWork.self, from: $0) }
        let fm = FileManager.default

        let people = (meeting?.participants ?? [])
            .filter { $0.isSelf != true }
            .map { LibraryPerson(name: $0.name, email: $0.email, isSelf: false, organizer: $0.organizer ?? false, response: $0.response) }
            .reduce(into: [LibraryPerson]()) { out, p in
                if !out.contains(where: { ($0.email != nil && $0.email == p.email) || ($0.email == nil && $0.name == p.name) }) {
                    out.append(p)
                }
            }
        let screens = manifest.screens ?? []
        let base = manifest.recordings.first?.startedAt ?? manifest.startedAt
        // A session that a crash cut off has no end. Its last sign of life stands in.
        let lastSign = (manifest.moments.map(\.endedAt) + screens.map(\.at) + transcript.map(\.endedAt)).max()
        let recordingMs = manifest.recordings.compactMap(\.durationMs).reduce(Int64(0), +)
        let duration = recordingMs > 0 ? recordingMs
            : (manifest.endedAt ?? lastSign).map { $0.milliseconds(since: manifest.startedAt) }
        let hasRecording = manifest.recordings.contains { fm.fileExists(atPath: folder.appendingPathComponent($0.file).path) }
        let title = meeting?.title.flatMap { $0.isEmpty ? nil : $0 } ?? manifest.title
        let insights = SessionInsights.load(folder: folder)
        let source = SessionInsights.fingerprint(manifest: manifest, transcript: transcript)
        let seenOn = screens.filter { !SessionTitle.isSystem($0.bundleId, $0.app ?? "") }
        var places: [String] = []
        for s in seenOn + manifest.moments.compactMap({ m in m.screen.map { ScreenChange(at: m.endedAt, $0) } }) {
            for part in [s.app, s.window.map(SessionTitle.clean), s.url.flatMap { URL(string: $0)?.host }].compactMap({ $0 })
            where !part.isEmpty && !places.contains(part) && places.count < 40 { places.append(part) }
        }
        var entry = LibraryEntry(
            id: manifest.id, folderPath: folder.path, title: title, meetingProvider: meeting?.providerName,
            meetingCode: meeting?.code, calendarEventId: meeting?.calendarEventId, meetingURL: meeting?.url,
            scheduledStart: meeting?.scheduledStart, scheduledEnd: meeting?.scheduledEnd,
            startedAt: manifest.startedAt, endedAt: manifest.endedAt, durationMs: duration,
            moments: manifest.moments.count, hasRecording: hasRecording, hasTranscript: !transcript.isEmpty,
            hasReviewPage: fm.fileExists(atPath: folder.appendingPathComponent("review.html").path),
            people: people, sync: .local, insights: insights,
            needsInsights: InsightsMaker.hasContent(manifest: manifest, transcript: transcript) && insights?.source != source)
        entry.spoken = SessionTitle.spoken(transcript)
        if SessionPrivacy.isMarked(folder: folder) { entry.keptFromAI = true }
        if manifest.demo == true { entry.isDemo = true }
        let away = OffloadManifest.load(folder: folder).files
        if !hasRecording, manifest.recordings.contains(where: { away[$0.file] != nil }) { entry.recordingElsewhere = true }
        entry.context = SessionTitle.context(screens: seenOn, moments: manifest.moments, end: manifest.endedAt ?? lastSign)
        entry.screens = places.isEmpty ? nil : places
        entry.actionItems = work?.items.count ?? 0
        entry.openItems = work?.items.filter { $0.status == .open || $0.status == .inProgress }.count ?? 0

        var lines = transcript.map { SearchDocument.Line(kind: .transcript, offsetMs: $0.offsetMs, text: $0.text) }
        lines += manifest.moments.map {
            SearchDocument.Line(kind: .moment, offsetMs: $0.videoOffsetMs ?? $0.endedAt.milliseconds(since: base),
                                text: SessionMarkdown.describeInk($0.strokes))
        }
        lines += seenOn.map {
            SearchDocument.Line(kind: .screen, offsetMs: max(0, $0.at.milliseconds(since: base)),
                                text: [$0.app, $0.window, $0.url].compactMap { $0 }.joined(separator: " · "))
        }
        lines += (work?.items ?? []).map {
            SearchDocument.Line(kind: .action, offsetMs: $0.videoOffsetMs, text: [$0.title, $0.detail].compactMap { $0 }.joined(separator: ". "))
        }
        let names = [title, manifest.title, insights?.title, entry.displayTitle, manifest.id]
        var summary: [String] = []
        if let text = insights?.summary { summary.append(text) }
        if let text = work?.summary?.text { summary.append(text) }
        if let insights { summary += insights.actionItems + insights.chapters.map(\.title) }
        var topics: [String] = []
        if let insights { topics = insights.topics + insights.tags + insights.keywords }
        let document = SearchDocument(
            key: folder.lastPathComponent, stamp: stamp, entry: (try? JSONEncoder().encode(entry)) ?? Data(),
            title: names.compactMap { $0 }.joined(separator: "\n"),
            people: people.map(\.searchText).joined(separator: "\n"),
            topics: topics.joined(separator: "\n"), summary: summary.joined(separator: "\n"), lines: lines)
        return (entry, document)
    }

    /// About `radius` characters on each side of the first match, cut between words, never inside one.
    /// The match stays near the start, so that a row of one line shows it.
    static func snippet(_ text: String, around word: String, radius: Int = 60) -> String {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let range = word.isEmpty ? nil : text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive])
        let from = range?.lowerBound ?? text.startIndex, to = range?.upperBound ?? text.startIndex
        let before = range == nil ? 0 : radius / 2, after = radius * 2 - before
        var start = text.index(from, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(to, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        // Whole words: start after a space, end before one.
        if start > text.startIndex, text[text.index(before: start)] != " ", let space = text[start..<from].firstIndex(of: " ") {
            start = text.index(after: space)
        }
        if end < text.endIndex, text[end] != " ", let space = text[to..<end].lastIndex(of: " ") { end = space }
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
            var response: String?
        }

        var title: String?
        var providerName: String?
        var code: String?
        var url: String?
        var calendarEventId: String?
        var scheduledStart: UTCStamp?
        var scheduledEnd: UTCStamp?
        var participants: [Participant]?
    }

    var meeting: Meeting?

    enum CodingKeys: String, CodingKey { case meeting }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        meeting = try? c.decodeIfPresent(Meeting.self, forKey: .meeting)
    }
}
